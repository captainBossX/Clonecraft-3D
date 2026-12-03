# Supabase setup for profile photos, order tracking, and confirmation email

The website uses the Supabase project already configured in `index.html`. The SQL migration below is repeatable and does not delete or rewrite existing orders, profiles, or files.

## 1. Apply the database and storage migration

1. Open the Supabase Dashboard for project `fhkxidoagrvopmhuxifq`.
2. Open **SQL Editor** and create a new query.
3. Paste and run [`migrations/20261203_profile_tracking.sql`](./migrations/20261203_profile_tracking.sql).
4. Confirm that `order-photos` and `profile-photos` are both private buckets.

The migration creates missing buckets as private, adds profile biography/avatar fields and a status-history table, and installs row-level storage policies. It refuses to continue if either bucket already exists as public. It does not backfill fictitious status events; history starts with status changes made after the migration.

If Supabase reports that a bucket is public, stop and review that bucket's existing use before changing it. Do not make either bucket public.

## 2. Enable confirmation email (optional)

Email is sent by the `order-confirmation` Supabase Edge Function after an order is successfully saved. It reads the order using the signed-in customer's JWT and the existing RLS rules; it does not use a service-role key.

1. Create an account with an email provider such as Resend and verify a sender domain/address.
2. Install and authenticate the Supabase CLI, then link the existing project:

   ```sh
   supabase login
   supabase link --project-ref fhkxidoagrvopmhuxifq
   ```

3. Set the provider credentials as server-side function secrets. Use your own verified sender; do not put these values in website JavaScript or commit them:

   ```sh
   supabase secrets set RESEND_API_KEY="your-provider-api-key" RESEND_FROM="Clone Craft 3D <orders@your-verified-domain.example>"
   ```

4. Deploy the function:

   ```sh
   supabase functions deploy order-confirmation
   ```

The function uses the Supabase URL and publishable/anon key injected by the Edge Functions runtime. It does not need `SUPABASE_SERVICE_ROLE_KEY`. Until the function and email secrets are configured, orders remain saved normally and the website displays a notice that it could not send the optional email.

## 3. Verify

- Check both buckets remain private and the migration's owner/admin policies are present.
- Sign in with an existing customer account and upload a profile image.
- Make a test order only in a non-production test project; never create a production test order without approval.
- Confirm customers can read only their own order rows and history, and admins can update statuses.
- If email is enabled, verify the sender domain and test delivery in the provider's test environment before using production customer data.
