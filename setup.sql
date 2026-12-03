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
  status text not null default 'Pending',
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
alter table public.orders add column if not exists status text not null default 'Pending';
alter table public.orders add column if not exists created_at timestamptz not null default now();
alter table public.orders add column if not exists updated_at timestamptz not null default now();
alter table public.orders alter column status set default 'Pending';
update public.orders set status = 'Pending' where status = 'New';

create index if not exists orders_user_created_at_idx
  on public.orders (user_id, created_at desc);

create or replace function public.place_order(
  p_customer_name text,
  p_customer_phone text,
  p_order_notes text,
  p_shipping_method text,
  p_address text,
  p_items jsonb
)
returns table (id uuid, total_price numeric, est_price text, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_customer_email text := (select auth.jwt() ->> 'email');
  v_line jsonb;
  v_category text;
  v_subject text;
  v_sub text;
  v_colour text;
  v_filament text;
  v_option_index integer;
  v_quantity integer;
  v_total_quantity integer := 0;
  v_unit_price numeric;
  v_line_total numeric;
  v_line_max numeric;
  v_total numeric := 0;
  v_total_max numeric := 0;
  v_has_custom boolean := false;
  v_option text;
  v_summary text;
  v_estimate text;
  v_height_text text;
  v_height numeric;
  v_photo_paths text[];
  v_all_photo_paths text[] := array[]::text[];
  v_valid_photo_count bigint;
  v_order_items jsonb := '[]'::jsonb;
  v_summaries text[] := array[]::text[];
  v_order_id uuid;
  v_created_at timestamptz;
  v_est_price text;
begin
  if v_user_id is null or v_customer_email is null then
    raise exception 'Sign in before placing an order.';
  end if;
  if p_customer_name is null or length(btrim(p_customer_name)) not between 1 and 200 then
    raise exception 'Enter a name between 1 and 200 characters.';
  end if;
  if p_customer_phone is not null and length(p_customer_phone) > 50 then
    raise exception 'Phone number must be 50 characters or fewer.';
  end if;
  if p_order_notes is not null and length(p_order_notes) > 2000 then
    raise exception 'Order notes must be 2000 characters or fewer.';
  end if;
  if p_shipping_method is null or p_shipping_method not in (
    'Standard shipping (calculated separately)',
    'Express shipping (additional cost)',
    'Local pickup (where offered)'
  ) then
    raise exception 'Choose a valid delivery method.';
  end if;
  if p_shipping_method = 'Local pickup (where offered)' then
    p_address := 'Local pickup';
  elsif p_address is null or length(btrim(p_address)) not between 1 and 500 then
    raise exception 'Enter a valid delivery address.';
  else
    p_address := btrim(p_address);
  end if;
  if coalesce(jsonb_typeof(p_items), '') <> 'array' then
    raise exception 'An order must contain between 1 and 20 items.';
  end if;
  if jsonb_array_length(p_items) not between 1 and 20 then
    raise exception 'An order must contain between 1 and 20 items.';
  end if;

  for v_line in select value from jsonb_array_elements(p_items) as lines(value)
  loop
    if jsonb_typeof(v_line) <> 'object' then
      raise exception 'An order item is invalid.';
    end if;

    v_category := v_line ->> 'category';
    v_subject := coalesce(v_line ->> 'subject', '');
    v_sub := v_line ->> 'sub';
    v_colour := v_line ->> 'colour';
    v_filament := v_line ->> 'filament';
    if coalesce(v_line ->> 'option_index', '') !~ '^[0-9]$' then
      raise exception 'An order item has an invalid option.';
    end if;
    v_option_index := (v_line ->> 'option_index')::integer;
    if coalesce(v_line ->> 'quantity', '') !~ '^[0-9]{1,2}$' then
      raise exception 'Each item quantity must be between 1 and 20.';
    end if;
    v_quantity := (v_line ->> 'quantity')::integer;
    if v_quantity not between 1 and 20 then
      raise exception 'Each item quantity must be between 1 and 20.';
    end if;
    v_total_quantity := v_total_quantity + v_quantity;
    if v_total_quantity > 100 then
      raise exception 'An order cannot contain more than 100 copies.';
    end if;
    if length(coalesce(v_line ->> 'notes', '')) > 1000 then
      raise exception 'Item instructions must be 1000 characters or fewer.';
    end if;

    v_height_text := nullif(btrim(v_line ->> 'height'), '');
    v_height := null;
    if v_height_text is not null then
      if length(v_height_text) > 5 or v_height_text !~ '^[0-9]{1,2}(\.[0-9]+)?$' then
        raise exception 'Preferred height must be a number from 1 to 30 inches.';
      end if;
      v_height := v_height_text::numeric;
      if v_height not between 1 and 30 or mod(v_height * 2, 1) <> 0 then
        raise exception 'Preferred height must be from 1 to 30 inches in half-inch steps.';
      end if;
    end if;

    if coalesce(jsonb_typeof(v_line -> 'photos'), '') <> 'array' then
      raise exception 'Each item must have between 1 and 100 uploaded photos.';
    end if;
    if jsonb_array_length(v_line -> 'photos') not between 1 and 100 then
      raise exception 'Each item must have between 1 and 100 uploaded photos.';
    end if;
    select array_agg(photo_path)
      into v_photo_paths
      from jsonb_array_elements_text(v_line -> 'photos') as photos(photo_path);
    select count(*)
      into v_valid_photo_count
      from storage.objects as stored
      where stored.bucket_id = 'order-photos'
        and stored.name = any(v_photo_paths)
        and (storage.foldername(stored.name))[1] = v_user_id::text;
    if v_valid_photo_count <> cardinality(v_photo_paths) then
      raise exception 'An uploaded photo is missing or does not belong to your account.';
    end if;
    v_all_photo_paths := v_all_photo_paths || v_photo_paths;

    if v_category = 'person' then
      if v_option_index not between 0 and 5 or v_subject <> 'Person' or v_sub is not null then
        raise exception 'Choose a valid person or group option.';
      end if;
      v_option := (array['1 person','2 people','3 people','4 people','5 people','6 people'])[v_option_index + 1];
    elsif v_category = 'object' then
      if v_option_index not between 0 and 2
         or v_sub is null
         or v_sub not in ('Car','Truck','Furniture','Kitchen','Other object')
         or v_subject <> v_sub then
        raise exception 'Choose a valid object type and size.';
      end if;
      v_option := (array['Small object','Medium object','Large / detailed object'])[v_option_index + 1];
    elsif v_category = 'photo' then
      if v_option_index not between 0 and 2
         or v_sub is null
         or v_sub not in ('Person or group','Car','Truck','Furniture','Kitchen','Other object')
         or v_subject <> v_sub
         or v_colour is not null
         or v_filament is not null then
        raise exception 'Choose a valid photo-to-3D model option.';
      end if;
      v_option := (array['Basic model','Detailed model','Highly detailed / complex model'])[v_option_index + 1];
    else
      raise exception 'Choose a valid product category.';
    end if;

    v_unit_price := null;
    v_estimate := null;
    if v_category in ('person','object') then
      if v_colour is null or v_colour not in ('Single colour','Multicolour') then
        raise exception 'Choose a valid model colour.';
      end if;
      if v_colour = 'Single colour' then
        if lower(coalesce(v_filament, '')) not in ('#e4e6e2','#8c948f','#2c302e','#2f7d5b','#b5654a') then
          raise exception 'Choose a valid filament colour.';
        end if;
        v_filament := lower(v_filament);
      elsif v_filament is not null then
        raise exception 'A filament colour is only valid for a single-colour model.';
      end if;
      if v_category = 'person' then
        if v_colour = 'Multicolour' then
          v_unit_price := case when v_option_index < 3 then 60 + (v_option_index * 10) else 80 + (10 * (v_option_index - 2)) end;
        else
          v_unit_price := case when v_option_index < 3 then 40 + (v_option_index * 10) else 60 + (10 * (v_option_index - 2)) end;
        end if;
        v_estimate := '$' || v_unit_price::text || ' each';
        v_summary := 'Person / group model: ' || v_option || ' - ' || v_colour;
      else
        if v_colour = 'Multicolour' then
          v_unit_price := (array[60,70,80])[v_option_index + 1];
        else
          v_unit_price := (array[40,50,70])[v_option_index + 1];
        end if;
        v_estimate := 'From $' || v_unit_price::text || ' each';
        v_summary := 'Object / custom model: ' || v_option || ' (' || v_sub || ') - ' || v_colour;
      end if;
    else
      if v_option_index = 0 then
        v_unit_price := 40;
        v_estimate := 'From $40 each';
      elsif v_option_index = 1 then
        v_unit_price := 50;
        v_estimate := 'From $50 to $70 each';
      else
        v_has_custom := true;
        v_estimate := 'Custom quote';
      end if;
      v_summary := 'Photo to 3D model: ' || v_option || ' (' || v_sub || ')';
    end if;

    v_line_total := v_unit_price * v_quantity;
    v_line_max := v_line_total;
    if v_category = 'photo' and v_option_index = 1 then
      v_line_max := 70 * v_quantity;
    end if;
    if v_line_total is null then
      v_has_custom := true;
    else
      v_total := v_total + v_line_total;
      v_total_max := v_total_max + v_line_max;
    end if;
    v_order_items := v_order_items || jsonb_build_array(jsonb_build_object(
      'summary', v_summary,
      'category', v_category,
      'option', v_option,
      'subject', v_subject,
      'quantity', v_quantity,
      'unit_price', v_unit_price,
      'line_total', v_line_total,
      'est', v_estimate,
      'colour', v_colour,
      'filament', v_filament,
      'height', v_height,
      'notes', nullif(v_line ->> 'notes', ''),
      'photos', to_jsonb(v_photo_paths)
    ));
    v_summaries := array_append(v_summaries, v_summary || ' x ' || v_quantity);
  end loop;

  if v_has_custom then
    v_est_price := case
      when v_total_max > v_total then '$' || v_total::text || ' to $' || v_total_max::text || ' + custom quote'
      when v_total > 0 then '$' || v_total::text || ' + custom quote'
      else 'Custom quote'
    end;
  elsif v_total_max > v_total then
    v_est_price := '$' || v_total::text || ' to $' || v_total_max::text;
  else
    v_est_price := '$' || v_total::text;
  end if;

  insert into public.orders as saved_order (
    user_id, customer_name, customer_email, customer_phone, item_type, notes,
    photo_path, photo_paths, est_price, total_price, items, shipping_method, address, status
  ) values (
    v_user_id, btrim(p_customer_name), v_customer_email, nullif(btrim(p_customer_phone), ''),
    array_to_string(v_summaries, ' | '), nullif(btrim(p_order_notes), ''),
    v_all_photo_paths[1], v_all_photo_paths, v_est_price,
    case when v_has_custom then null else v_total end,
    v_order_items, p_shipping_method, p_address, 'Pending'
  )
  returning saved_order.id, saved_order.created_at into v_order_id, v_created_at;

  return query
    select v_order_id,
           case when v_has_custom then null else v_total end,
           v_est_price,
           v_created_at;
end;
$$;

revoke all on function public.place_order(text,text,text,text,text,jsonb) from public, anon;
grant execute on function public.place_order(text,text,text,text,text,jsonb) to authenticated;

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
revoke insert (
  user_id, customer_name, customer_email, customer_phone, item_type, notes,
  photo_path, photo_paths, est_price, total_price, items, shipping_method, address
) on public.orders from anon, authenticated;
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
