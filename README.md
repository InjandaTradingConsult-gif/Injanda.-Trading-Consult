# Injanda Trading & Consult — Online Shop + Admin

## Files
- `index.html` storefront, login, customer sign-up and admin panel (one file)
- `config.js` Supabase URL and anon key (public by design; security comes from the RLS policies)
- `supabase/clear-sample-data.sql` optional: empties products/banners/categories if old sample data was imported
- `supabase/schema.sql` database, policies, storage bucket and realtime (safe to run again)

## Go live (one central database, any number of devices)
1. Supabase > SQL Editor > paste `supabase/schema.sql` > Run.
2. Authentication > Users > Add user: email `123@admin.injanda.app`, password `123@injanda`, tick "Auto Confirm User".
   Typing `123` / `123` on the site logs in as this admin account.
3. Authentication > Providers > Email: turn off "Confirm email" if customers should sign up and use the site at once.
4. Put the URL and anon key in `config.js` (the `/rest/v1/` ending is removed automatically if you paste it).
5. Upload the `shop` folder to a static host over HTTPS (Netlify, Vercel, GitHub Pages).
6. Open the site, log in as admin. The shop starts empty: add Categories, then Products (with photos), then Homepage banners.
7. In the product/banner form press the pencil on a photo to zoom, move and frame it; the framing is saved with the image and used everywhere.
8. Change the admin password in Supabase (Authentication > Users) before public launch.

## How the devices stay in sync
- Products, banners, categories, stock and quote requests live in Supabase.
- Storefront and admin refresh automatically when data changes (Supabase Realtime).
- Cart and wish-list are kept per browser on purpose.

## Fix profile (admin cannot log in on the website)
If the login window closes but the header still says "Log in", or the window shows
"This account has no profile row", run this in SQL Editor and then log in again:

```sql
insert into public.profiles (id, email, role)
select id, email, 'admin' from auth.users where email = '123@admin.injanda.app'
on conflict (id) do update set role = 'admin';
```

To test that the profile is readable for a logged-in user, run:

```sql
select * from public.my_profile();   -- returns your own row after logging in on the site
```

## Troubleshooting
- The status pill at the bottom-left shows the connection state. Click it to hide it.
- A red bar at the top means a JavaScript or database error; its message tells you what to fix.
- Without keys in `config.js` the site runs in demo mode (data stays in that browser only).

## v3: checkout, payments, orders
- Run `supabase/schema.sql` again in SQL Editor. It adds orders, payment settings and a private `slips` bucket, and fills the default categories (only if the category table is empty).
- Admin > **Payments & shipping**: enter bank account, PromptPay (mobile number or 13-digit tax ID) and the shipping fee. Customers see these at checkout.
- Customers log in, add priced items to the cart, then **Checkout**: choose PromptPay QR or bank transfer, and attach the payment slip. Items without a price go through **quote request** instead.
- Admin > **Orders**: see every order, change its status (Awaiting payment > Paid > Preparing > Shipped > Completed, or Cancelled). Cancelling gives the reserved stock back.
- Prices, totals and stock are checked inside the database (`place_order`), so the browser cannot change a price.
- Product form: paste a whole row (tab-separated, in the field order shown) or "Label: value" lines into the box at the top, then press **Fill & add product** to save in one step.
- Login is per browser tab. A new visit always starts logged out; nobody is logged in as admin automatically.
- Not included: card payment. Card gateways (for example Omise or Stripe) need a server-side step with secret keys, so they cannot run from this static site alone. Ask for this to be added when you are ready.
