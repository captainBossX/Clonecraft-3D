create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  full_name text,
  phone text,
  address_line text,
  suburb text,
  state text,
  postcode text,
  country text,
  is_admin boolean not null default false,
  created_at timestamptz not null default now()
);

alter table public.profiles add column if not exists email text;
alter table public.profiles add column if not exists full_name text;
alter table public.profiles add column if not exists phone text;
alter table public.profiles add column if not exists address_line text;
alter table public.profiles add column if not exists suburb text;
alter table public.profiles add column if not exists state text;
alter table public.profiles add column if not exists postcode text;
alter table public.profiles add column if not exists country text;
alter table public.profiles add column if not exists is_admin boolean not null default false;
alter table public.profiles add column if not exists created_at timestamptz not null default now();

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  customer_name text not null,
  customer_email text not null,
  customer_phone text,
  item_type text,
  notes text,
  photo_path text,
  photo_paths text[] not null default '{}',
  est_price text,
  total_price numeric,
  quote_amount numeric,
  items jsonb not null default '[]'::jsonb,
  shipping_method text,
  address text,
  status text not null default 'New',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.orders add column if not exists customer_name text;
alter table public.orders add column if not exists customer_email text;
alter table public.orders add column if not exists customer_phone text;
alter table public.orders add column if not exists item_type text;
alter table public.orders add column if not exists notes text;
alter table public.orders add column if not exists photo_path text;
alter table public.orders add column if not exists photo_paths text[] not null default '{}';
alter table public.orders add column if not exists est_price text;
alter table public.orders add column if not exists total_price numeric;
alter table public.orders add column if not exists quote_amount numeric;
alter table public.orders add column if not exists items jsonb not null default '[]'::jsonb;
alter table public.orders add column if not exists shipping_method text;
alter table public.orders add column if not exists address text;
alter table public.orders add column if not exists status text not null default 'New';
alter table public.orders add column if not exists created_at timestamptz not null default now();
alter table public.orders add column if not exists updated_at timestamptz not null default now();

create index if not exists orders_user_created_at_idx
  on public.orders (user_id, created_at desc);

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email)
  values (new.id, new.email)
  on conflict (id) do update set email = excluded.email;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

insert into public.profiles (id, email)
select id, email from auth.users
on conflict (id) do update set email = excluded.email;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and is_admin = true
  );
$$;

revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

create or replace function public.set_profile_admin(target_user uuid, make_admin boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Administrator access required';
  end if;
  update public.profiles
  set is_admin = make_admin
  where id = target_user;
end;
$$;

revoke all on function public.set_profile_admin(uuid, boolean) from public, anon;
grant execute on function public.set_profile_admin(uuid, boolean) to authenticated;

alter table public.profiles enable row level security;
alter table public.orders enable row level security;

drop policy if exists "Users can view own profile" on public.profiles;
create policy "Users can view own profile"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "Users can update own profile" on public.profiles;
create policy "Users can update own profile"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()))
  with check (id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "Users can insert own profile" on public.profiles;
create policy "Users can insert own profile"
  on public.profiles for insert to authenticated
  with check (id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "Users can view own orders" on public.orders;
create policy "Users can view own orders"
  on public.orders for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "Users can place own orders" on public.orders;
create policy "Users can place own orders"
  on public.orders for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and customer_email = (select auth.jwt() ->> 'email')
  );

drop policy if exists "Admins can update orders" on public.orders;
create policy "Admins can update orders"
  on public.orders for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to anon, authenticated;
grant insert (id, email, full_name, phone, address_line, suburb, state, postcode, country)
  on public.profiles to authenticated;
grant update (full_name, phone, address_line, suburb, state, postcode, country)
  on public.profiles to authenticated;

revoke all on public.orders from anon, authenticated;
grant select on public.orders to anon, authenticated;
grant insert (
  user_id, customer_name, customer_email, customer_phone, item_type, notes,
  photo_path, photo_paths, est_price, total_price, items, shipping_method, address
) on public.orders to authenticated;
grant update (status, quote_amount, updated_at) on public.orders to authenticated;

insert into storage.buckets (id, name, public)
values ('order-photos', 'order-photos', false)
on conflict (id) do update set public = false;

drop policy if exists "Users upload own order photos" on storage.objects;
create policy "Users upload own order photos"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'order-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "Users view own order photos" on storage.objects;
create policy "Users view own order photos"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'order-photos'
    and (
      (storage.foldername(name))[1] = (select auth.uid())::text
      or (select public.is_admin())
    )
  );

drop policy if exists "Users remove own order photos" on storage.objects;
create policy "Users remove own order photos"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'order-photos'
    and (
      (storage.foldername(name))[1] = (select auth.uid())::text
      or (select public.is_admin())
    )
  );

-- After creating your account, grant the first administrator in the SQL Editor:
-- update public.profiles set is_admin = true where lower(email) = lower('your@email.example');
