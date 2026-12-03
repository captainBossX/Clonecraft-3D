-- Safe, repeatable migration for customer profile enhancements and order tracking.
-- Does not delete orders, profiles, or stored files. Run in the Supabase SQL Editor.

begin;

alter table public.profiles add column if not exists bio text;
alter table public.profiles add column if not exists avatar_path text;

grant insert (bio, avatar_path) on public.profiles to authenticated;
grant update (bio, avatar_path) on public.profiles to authenticated;

create table if not exists public.order_status_history (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders(id) on delete cascade,
  changed_by uuid references auth.users(id) on delete set null,
  old_status text not null,
  new_status text not null,
  changed_at timestamptz not null default now()
);

create index if not exists order_status_history_order_changed_idx
  on public.order_status_history (order_id, changed_at);

alter table public.order_status_history enable row level security;
revoke all on public.order_status_history from public, anon, authenticated;
grant select (order_id, old_status, new_status, changed_at)
  on public.order_status_history to authenticated;

drop policy if exists "Customers and admins can view order status history"
  on public.order_status_history;
create policy "Customers and admins can view order status history"
  on public.order_status_history for select to authenticated
  using (
    exists (
      select 1
      from public.orders as saved_order
      where saved_order.id = public.order_status_history.order_id
        and (
          saved_order.user_id = (select auth.uid())
          or (select public.is_admin())
        )
    )
  );

create or replace function public.record_order_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.updated_at := now();
  if new.status is distinct from old.status then
    insert into public.order_status_history (order_id, changed_by, old_status, new_status)
    values (new.id, (select auth.uid()), old.status, new.status);
  end if;
  return new;
end;
$$;

revoke all on function public.record_order_status_change() from public, anon, authenticated;

drop trigger if exists record_order_status_change on public.orders;
create trigger record_order_status_change
  before update on public.orders
  for each row execute function public.record_order_status_change();

insert into storage.buckets (id, name, public)
values ('order-photos', 'order-photos', false)
on conflict (id) do nothing;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'profile-photos',
  'profile-photos',
  false,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do nothing;

do $$
begin
  if exists (
    select 1 from storage.buckets
    where id in ('order-photos', 'profile-photos') and public
  ) then
    raise exception 'Order and profile photo buckets must remain private.';
  end if;
end;
$$;

update storage.buckets
set file_size_limit = 5242880,
    allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']
where id = 'profile-photos' and public = false;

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

drop policy if exists "Users upload own profile photos" on storage.objects;
create policy "Users upload own profile photos"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "Users update own profile photos" on storage.objects;
create policy "Users update own profile photos"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  )
  with check (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "Users view own profile photos" on storage.objects;
create policy "Users view own profile photos"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'profile-photos'
    and (
      (storage.foldername(name))[1] = (select auth.uid())::text
      or (select public.is_admin())
    )
  );

drop policy if exists "Users remove own profile photos" on storage.objects;
create policy "Users remove own profile photos"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

commit;
