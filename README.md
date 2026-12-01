# NexaBank v5

A static, single-page demo bank for GitHub Pages. Supabase provides authentication, Postgres data, row-level security, transfers, and audit records. No real money is held or moved.

## Set up Supabase

1. Create a project at [supabase.com](https://supabase.com/) and wait for the database to finish provisioning.
2. In the Supabase dashboard, open **Authentication > Providers > Email** and turn off **Confirm email** while testing. You can turn it back on later; customers will then need to confirm their email before logging in.
3. Open **SQL Editor**, create a query, paste in all of [`schema.sql`](./schema.sql), and run it once.
4. Open **Project Settings > API**. Copy the Project URL and the `anon` public key. In [`index.html`](./index.html), replace `https://YOUR-PROJECT.supabase.co` and `YOUR_SUPABASE_ANON_KEY` in the two config constants near the top of the script.
5. In the app, create an account with the email you want to use as the administrator. After that account has been created, return to **SQL Editor** and run the final commented `UPDATE` statement from `schema.sql`, replacing `YOU@EMAIL.COM` with that email. This promotes that profile to admin.

## Publish on GitHub Pages

1. Create a GitHub repository and add `index.html`, `schema.sql`, and this `README.md` to its `main` branch.
2. Push the files to GitHub.
3. In the repository, open **Settings > Pages**. Under **Build and deployment**, choose **Deploy from a branch**, select the `main` branch and `/ (root)` folder, then save.
4. After GitHub Pages finishes publishing, your site URL will be:

   `https://username.github.io/repo-name/`

Replace `username` and `repo-name` with your GitHub username and repository name. It may take a few minutes for the first deployment to appear.

## Demo notes

- Each sign-up receives a database-generated customer ID, account number, and zero starting balance.
- Balances and transaction history are stored in Supabase. Row-level security and database functions enforce account access and banking actions.
- Transfers are limited to ₹5,00,000 per transaction. An administrator can deposit or withdraw funds and must enter a reason.
- Only use test customer information. The site is a demonstration, not a real financial service.
