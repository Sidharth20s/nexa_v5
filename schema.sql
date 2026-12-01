-- NexaBank v5 demo schema. Run once in the Supabase SQL Editor.

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  role text not null default 'user' check (role in ('user', 'admin')),
  customer_id text not null unique,
  account_no text not null unique,
  balance numeric(14, 2) not null default 0 check (balance >= 0),
  created_at timestamptz not null default now()
);

create table if not exists public.transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  kind text not null check (kind in ('sent', 'received', 'deposit', 'withdrawal')),
  amount numeric(14, 2) not null check (amount > 0),
  balance_after numeric(14, 2) not null check (balance_after >= 0),
  note text,
  created_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(trim(title)) > 0),
  description text not null check (length(trim(description)) > 0),
  created_at timestamptz not null default now()
);

create table if not exists public.audit_log (
  id uuid primary key default gen_random_uuid(),
  actor uuid not null,
  action text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists transactions_user_created_idx
  on public.transactions (user_id, created_at desc);
create index if not exists audit_log_created_idx
  on public.audit_log (created_at desc);

alter table public.profiles enable row level security;
alter table public.transactions enable row level security;
alter table public.products enable row level security;
alter table public.audit_log enable row level security;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role = 'admin'
  );
$$;

revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

create or replace function public.create_customer_profile()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  generated_customer_id text;
  generated_account_no text;
  attempt integer := 0;
  customer_name text;
begin
  customer_name := coalesce(
    nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''),
    'Customer'
  );

  loop
    attempt := attempt + 1;
    if attempt > 20 then
      raise exception 'Could not generate a unique customer identity. Please try again.';
    end if;

    generated_customer_id := 'CUST-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
    generated_account_no := 'NXB' || lpad((floor(random() * 10000000000)::bigint)::text, 10, '0');

    begin
      insert into public.profiles (id, full_name, customer_id, account_no)
      values (new.id, customer_name, generated_customer_id, generated_account_no);
      return new;
    exception when unique_violation then
      -- A collision on either generated identifier is retried.
      null;
    end;
  end loop;
end;
$$;

drop trigger if exists on_auth_user_created_nexabank on auth.users;
create trigger on_auth_user_created_nexabank
  after insert on auth.users
  for each row execute function public.create_customer_profile();
revoke all on function public.create_customer_profile() from public, anon, authenticated;

drop policy if exists "Profiles are visible to their owner or admins" on public.profiles;
create policy "Profiles are visible to their owner or admins"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "Transactions are visible to their owner or admins" on public.transactions;
create policy "Transactions are visible to their owner or admins"
  on public.transactions for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "Authenticated users can view offerings" on public.products;
create policy "Authenticated users can view offerings"
  on public.products for select to authenticated
  using (true);

drop policy if exists "Admins can add offerings" on public.products;
create policy "Admins can add offerings"
  on public.products for insert to authenticated
  with check ((select public.is_admin()));

drop policy if exists "Admins can remove offerings" on public.products;
create policy "Admins can remove offerings"
  on public.products for delete to authenticated
  using ((select public.is_admin()));

drop policy if exists "Admins can view audit log" on public.audit_log;
create policy "Admins can view audit log"
  on public.audit_log for select to authenticated
  using ((select public.is_admin()));

revoke all on table public.profiles, public.transactions, public.products, public.audit_log
  from public, anon, authenticated;
grant select on table public.profiles, public.transactions, public.products, public.audit_log
  to authenticated;
grant insert, delete on table public.products to authenticated;

create or replace function public.transfer(to_account text, amt numeric, note text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  sender_id uuid := auth.uid();
  recipient_id uuid;
  sender_account text;
  recipient_account text;
  sender_balance numeric(14, 2);
  recipient_balance numeric(14, 2);
begin
  if sender_id is null then
    raise exception 'You must be logged in to send money.';
  end if;
  if amt is null or amt <= 0 or amt > 500000 or amt <> round(amt, 2) then
    raise exception 'Transfer amount must be greater than zero, no more than 500000, and have at most two decimal places.';
  end if;
  if to_account is null or length(trim(to_account)) = 0 then
    raise exception 'Enter a recipient account number.';
  end if;

  select id into recipient_id
  from public.profiles
  where account_no = upper(trim(to_account));

  if recipient_id is null then
    raise exception 'The recipient account was not found.';
  end if;
  if recipient_id = sender_id then
    raise exception 'You cannot send money to your own account.';
  end if;

  -- Acquire both account locks in a stable order to avoid transfer deadlocks.
  perform id
  from public.profiles
  where id in (sender_id, recipient_id)
  order by id
  for update;

  select balance, account_no into sender_balance, sender_account
  from public.profiles where id = sender_id;
  select balance, account_no into recipient_balance, recipient_account
  from public.profiles where id = recipient_id;

  if sender_balance is null or recipient_balance is null then
    raise exception 'One of the accounts is no longer available.';
  end if;
  if sender_balance < amt then
    raise exception 'Insufficient balance for this transfer.';
  end if;

  update public.profiles set balance = sender_balance - amt where id = sender_id;
  update public.profiles set balance = recipient_balance + amt where id = recipient_id;

  insert into public.transactions (user_id, kind, amount, balance_after, note)
  values
    (sender_id, 'sent', amt, sender_balance - amt, note),
    (recipient_id, 'received', amt, recipient_balance + amt, note);

  insert into public.audit_log (actor, action, details)
  values (
    sender_id,
    'transfer',
    jsonb_build_object(
      'from_account', sender_account,
      'to_account', recipient_account,
      'amount', amt,
      'reason', coalesce(note, '')
    )
  );
end;
$$;

create or replace function public.admin_adjust(target uuid, amt numeric, note text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_id uuid := auth.uid();
  target_balance numeric(14, 2);
  target_account text;
  transaction_kind text;
  audit_action text;
begin
  if actor_id is null or not public.is_admin() then
    raise exception 'Only an administrator can adjust balances.';
  end if;
  if target is null then
    raise exception 'Choose a customer account.';
  end if;
  if amt is null or amt = 0
     or amt::text in ('NaN', 'Infinity', '-Infinity')
     or amt <> round(amt, 2) then
    raise exception 'Adjustment amount must be non-zero and have at most two decimal places.';
  end if;
  if note is null or length(trim(note)) = 0 then
    raise exception 'A reason is required for every balance adjustment.';
  end if;

  select balance, account_no into target_balance, target_account
  from public.profiles
  where id = target
  for update;

  if target_balance is null then
    raise exception 'The customer account was not found.';
  end if;
  if target_balance + amt < 0 then
    raise exception 'This withdrawal would make the balance negative.';
  end if;
  if target_balance + amt > 999999999999.99 then
    raise exception 'This adjustment exceeds the account balance limit.';
  end if;

  transaction_kind := case when amt > 0 then 'deposit' else 'withdrawal' end;
  audit_action := case when amt > 0 then 'admin_deposit' else 'admin_withdrawal' end;

  update public.profiles set balance = target_balance + amt where id = target;

  insert into public.transactions (user_id, kind, amount, balance_after, note)
  values (target, transaction_kind, abs(amt), target_balance + amt, trim(note));

  insert into public.audit_log (actor, action, details)
  values (
    actor_id,
    audit_action,
    jsonb_build_object(
      'target_user_id', target,
      'account_no', target_account,
      'amount', abs(amt),
      'reason', trim(note)
    )
  );
end;
$$;

revoke all on function public.transfer(text, numeric, text) from public, anon;
revoke all on function public.admin_adjust(uuid, numeric, text) from public, anon;
grant execute on function public.transfer(text, numeric, text) to authenticated;
grant execute on function public.admin_adjust(uuid, numeric, text) to authenticated;

-- Promote yourself after signing up:
-- update public.profiles set role = 'admin' where id = (select id from auth.users where email = 'YOU@EMAIL.COM');
