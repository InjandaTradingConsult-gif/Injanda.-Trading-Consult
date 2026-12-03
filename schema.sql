-- Injanda Trading & Consult — Supabase schema. Safe to run again (SQL Editor > Run).
create extension if not exists pgcrypto;

create table if not exists profiles(
  id uuid primary key references auth.users on delete cascade,
  email text, full_name text, company text, phone text, country text,
  role text not null default 'customer' check (role in ('customer','admin')),
  created_at timestamptz default now());
create table if not exists categories(
  slug text primary key, name text not null, sort int default 0);
create table if not exists products(
  id uuid primary key default gen_random_uuid(),
  sku text unique, name text not null, category text references categories(slug) on update cascade,
  type text default 'product' check (type in ('product','service')),
  price numeric, stock int default 0, low_stock int default 5,
  description text default '', specs text default '', images text[] default '{}',
  featured boolean default false, active boolean default true,
  created_at timestamptz default now(), updated_at timestamptz default now());
create table if not exists stock_log(
  id bigserial primary key, product_id uuid references products(id) on delete cascade,
  delta int, note text, by_user uuid default auth.uid(), created_at timestamptz default now());
create table if not exists banners(
  id uuid primary key default gen_random_uuid(),
  eyebrow text, title text, sub text, cta text default 'Explore products', link text default '#shop',
  image text, sort int default 0, active boolean default true);
create table if not exists quotes(
  id uuid primary key default gen_random_uuid(), user_id uuid default auth.uid(),
  name text, company text, email text, phone text, message text,
  items jsonb default '[]', status text default 'new' check (status in ('new','in_progress','quoted','closed')),
  created_at timestamptz default now());

create or replace function is_admin() returns boolean language sql security definer stable as
$$ select exists(select 1 from profiles where id=auth.uid() and role='admin') $$;

-- Profile on sign-up; the built-in admin account (login "123") becomes admin automatically.
create or replace function handle_new_user() returns trigger language plpgsql security definer as $$
begin
  insert into profiles(id,email,full_name,company,phone,country,role)
  values(new.id,new.email,new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'company',
         new.raw_user_meta_data->>'phone',new.raw_user_meta_data->>'country',
         case when new.email='123@admin.injanda.app' then 'admin' else 'customer' end);
  return new; end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- Atomic stock change (+/-) with history
create or replace function adjust_stock(pid uuid, d int, n text default '') returns int
language plpgsql security definer as $$
declare s int; begin
  if not is_admin() then raise exception 'admin only'; end if;
  update products set stock=greatest(0,coalesce(stock,0)+d),updated_at=now() where id=pid returning stock into s;
  insert into stock_log(product_id,delta,note) values(pid,d,n); return s; end $$;

-- Returns the logged-in user's own profile. Security definer = not blocked by table RLS.
create or replace function my_profile() returns profiles
language sql security definer stable set search_path = public as
$$ select * from public.profiles where id = auth.uid() $$;
grant execute on function my_profile() to anon, authenticated;

-- Row Level Security
alter table profiles enable row level security; alter table categories enable row level security;
alter table products enable row level security; alter table stock_log enable row level security;
alter table banners enable row level security; alter table quotes enable row level security;
drop policy if exists "pub read cat" on categories;
create policy "pub read cat" on categories for select using(true);
drop policy if exists "admin cat" on categories;
create policy "admin cat" on categories for all using(is_admin()) with check(is_admin());
drop policy if exists "pub read prod" on products;
create policy "pub read prod" on products for select using(active or is_admin());
drop policy if exists "admin prod" on products;
create policy "admin prod" on products for all using(is_admin()) with check(is_admin());
drop policy if exists "pub read banner" on banners;
create policy "pub read banner" on banners for select using(active or is_admin());
drop policy if exists "admin banner" on banners;
create policy "admin banner" on banners for all using(is_admin()) with check(is_admin());
drop policy if exists "own profile" on profiles;
create policy "own profile" on profiles for select using(id=auth.uid() or is_admin());
drop policy if exists "edit own profile" on profiles;
create policy "edit own profile" on profiles for update using(id=auth.uid()) with check(id=auth.uid() and role='customer');
drop policy if exists "admin profile" on profiles;
create policy "admin profile" on profiles for all using(is_admin()) with check(is_admin());
drop policy if exists "admin log" on stock_log;
create policy "admin log" on stock_log for all using(is_admin()) with check(is_admin());
drop policy if exists "send quote" on quotes;
create policy "send quote" on quotes for insert with check(true);
drop policy if exists "own quotes" on quotes;
create policy "own quotes" on quotes for select using(user_id=auth.uid() or is_admin());
drop policy if exists "admin quotes" on quotes;
create policy "admin quotes" on quotes for update using(is_admin());

-- Public image bucket (products, banners; GIF / WebP / MP4 allowed)
insert into storage.buckets(id,name,public) values('media','media',true) on conflict do nothing;
drop policy if exists "media read" on storage.objects;
create policy "media read" on storage.objects for select using(bucket_id='media');
drop policy if exists "media admin write" on storage.objects;
create policy "media admin write" on storage.objects for all using(bucket_id='media' and is_admin()) with check(bucket_id='media' and is_admin());

-- Realtime: storefront and admin refresh automatically when data changes on any device
do $$ declare t text; begin
  foreach t in array array['products','banners','categories','quotes'] loop
    begin execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null; end;
  end loop;
end $$;

-- ===== v3: default categories, orders, payments, payment slips (safe to run again) =====
-- Default categories (only when the table is empty) — same names as the storefront menu.
insert into categories(slug,name,sort)
select v.slug,v.name,v.sort from (values
  ('web-up-kites','Web Up Kites',1),
  ('washing-dampening','Washing & Dampening',2),
  ('rollers-rings','Rollers & Rings',3),
  ('blades-cutting','Blades & Cutting',4),
  ('folding-stitching','Folding & Stitching',5),
  ('plastic-special-parts','Plastic & Special Parts',6),
  ('electrical-repair','Electrical Repair',7),
  ('manufacturing-service','Manufacturing & Service',8)
) as v(slug,name,sort)
where not exists(select 1 from categories);

-- Shop settings: bank account, PromptPay, shipping fee (key = 'payment')
create table if not exists settings(key text primary key, value jsonb not null default '{}'::jsonb);

-- Orders. Prices and totals are calculated in the database (place_order), never trusted from the browser.
create table if not exists orders(
  id uuid primary key default gen_random_uuid(),
  order_no text unique not null,
  user_id uuid references auth.users on delete set null,
  customer jsonb not null default '{}'::jsonb,
  items jsonb not null default '[]'::jsonb,
  subtotal numeric not null default 0,
  shipping numeric not null default 0,
  total numeric not null default 0,
  payment_method text not null default 'promptpay' check (payment_method in ('promptpay','bank')),
  status text not null default 'pending_payment' check (status in ('pending_payment','paid','preparing','shipped','done','cancelled')),
  slip_path text,
  created_at timestamptz default now(),
  updated_at timestamptz default now());

alter table settings enable row level security;
alter table orders enable row level security;
drop policy if exists "pub read settings" on settings;
create policy "pub read settings" on settings for select using(true);
drop policy if exists "admin settings" on settings;
create policy "admin settings" on settings for all using(is_admin()) with check(is_admin());
drop policy if exists "own orders" on orders;
create policy "own orders" on orders for select using(user_id=auth.uid() or is_admin());
drop policy if exists "admin orders" on orders;
create policy "admin orders" on orders for all using(is_admin()) with check(is_admin());

-- Place an order: must be logged in; prices read from products; stock reserved atomically.
create or replace function place_order(p_items jsonb, p_customer jsonb, p_method text) returns orders
language plpgsql security definer set search_path=public as $$
declare o orders; it jsonb; pr products; q int; ship numeric := 0; sub numeric := 0;
  lines jsonb := '[]'::jsonb; no text;
begin
  if auth.uid() is null then raise exception 'Please log in before ordering'; end if;
  if p_method not in ('promptpay','bank') then raise exception 'Unknown payment method'; end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Your cart is empty'; end if;
  no := 'INJ-'||to_char(now(),'YYMMDD')||'-'||upper(substr(md5(random()::text||clock_timestamp()::text),1,5));
  for it in select * from jsonb_array_elements(p_items) loop
    q := greatest(1,(it->>'qty')::int);
    select * into pr from products where id=(it->>'id')::uuid and active for update;
    if not found then raise exception 'A product in your cart is no longer available'; end if;
    if pr.price is null then raise exception '"%" has no price, request a quote instead', pr.name; end if;
    if pr.type='product' then
      if pr.stock < q then raise exception 'Not enough stock for "%" (left: %)', pr.name, pr.stock; end if;
      update products set stock=stock-q, updated_at=now() where id=pr.id;
      insert into stock_log(product_id,delta,note) values(pr.id,-q,'Order '||no);
    end if;
    sub := sub + pr.price*q;
    lines := lines || jsonb_build_array(jsonb_build_object('id',pr.id,'sku',pr.sku,'name',pr.name,'qty',q,
      'price',pr.price,'line',pr.price*q,'tracked',pr.type='product'));
  end loop;
  select coalesce((value->>'shipping')::numeric,0) into ship from settings where key='payment';
  insert into orders(order_no,user_id,customer,items,subtotal,shipping,total,payment_method,status)
  values(no,auth.uid(),coalesce(p_customer,'{}'::jsonb),lines,sub,coalesce(ship,0),sub+coalesce(ship,0),p_method,'pending_payment')
  returning * into o;
  return o;
end $$;

-- Change order status (admin). Customers may only cancel their own unpaid order.
-- Cancelling returns the reserved stock.
create or replace function set_order_status(p_id uuid, p_status text) returns orders
language plpgsql security definer set search_path=public as $$
declare o orders; it jsonb; begin
  select * into o from orders where id=p_id for update;
  if not found then raise exception 'Order not found'; end if;
  if not is_admin() then
    if not (o.user_id=auth.uid() and o.status='pending_payment' and p_status='cancelled') then raise exception 'Not allowed'; end if;
  end if;
  if o.status='cancelled' and p_status<>'cancelled' then raise exception 'Cancelled orders cannot be reopened'; end if;
  if p_status='cancelled' and o.status<>'cancelled' then
    for it in select * from jsonb_array_elements(o.items) loop
      if coalesce((it->>'tracked')::boolean,false) then
        update products set stock=stock+(it->>'qty')::int, updated_at=now() where id=(it->>'id')::uuid;
        insert into stock_log(product_id,delta,note) values((it->>'id')::uuid,(it->>'qty')::int,'Cancelled '||o.order_no);
      end if;
    end loop;
  end if;
  update orders set status=p_status, updated_at=now() where id=p_id returning * into o;
  return o;
end $$;

-- Attach a payment slip path to an order (customer: own unpaid order; admin: any)
create or replace function attach_slip(p_id uuid, p_path text) returns void
language plpgsql security definer set search_path=public as $$
begin
  update orders set slip_path=p_path, updated_at=now()
   where id=p_id and (is_admin() or (user_id=auth.uid() and status='pending_payment'));
  if not found then raise exception 'Cannot attach a slip to this order'; end if;
end $$;

-- Private bucket for payment slips. Each file sits in a folder named after the customer's user id.
insert into storage.buckets(id,name,public) values('slips','slips',false) on conflict do nothing;
drop policy if exists "slip upload" on storage.objects;
create policy "slip upload" on storage.objects for insert to authenticated with check(bucket_id='slips');
drop policy if exists "slip read" on storage.objects;
create policy "slip read" on storage.objects for select
  using(bucket_id='slips' and (is_admin() or (storage.foldername(name))[1]=auth.uid()::text));

-- Realtime for orders and settings
do $$ declare t text; begin
  foreach t in array array['orders','settings'] loop
    begin execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null; end;
  end loop;
end $$;
