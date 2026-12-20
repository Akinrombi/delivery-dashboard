-- Consolidated source for the Zenzora missing-item decision and vendor-to-rider handover feature.
-- Applied to Supabase project glkutdkwbrjpiuqcmgwe on 2026-12-13.
-- Reuses the existing orders.items JSONB and wallet/refund ledger tables.

alter table public.orders
  add column if not exists has_pending_change boolean not null default false,
  add column if not exists refunded_amount numeric(12,2) not null default 0,
  add column if not exists is_partially_refunded boolean not null default false;

create table if not exists public.order_change_requests (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  customer_id uuid not null references auth.users(id) on delete cascade,
  change_type text not null check (change_type in ('substitution','partial_refund','full_cancel')),
  missing_items jsonb not null default '[]'::jsonb,
  remaining_items jsonb not null default '[]'::jsonb,
  replacement_options jsonb not null default '[]'::jsonb,
  reason text not null,
  original_total numeric(12,2) not null,
  remaining_total numeric(12,2) not null default 0,
  refund_amount numeric(12,2) not null default 0,
  discount_refund numeric(12,2) not null default 0,
  status text not null default 'pending_customer'
    check (status in ('pending_customer','accepted_partial','cancelled_full','rejected','expired','replacement_requested','replacement_accepted')),
  expires_at timestamptz not null default (now() + interval '5 minutes'),
  responded_at timestamptz,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint order_change_requests_items_array check (jsonb_typeof(missing_items) = 'array'),
  constraint order_change_requests_remaining_array check (jsonb_typeof(remaining_items) = 'array'),
  constraint order_change_requests_amounts_nonnegative check (original_total >= 0 and remaining_total >= 0 and refund_amount >= 0)
);

alter table public.order_change_requests add column if not exists replacement_options jsonb not null default '[]'::jsonb;
alter table public.order_change_requests drop constraint if exists order_change_requests_status_check;
alter table public.order_change_requests add constraint order_change_requests_status_check
  check (status in ('pending_customer','accepted_partial','cancelled_full','rejected','expired','replacement_requested','replacement_accepted'));

create index if not exists order_change_requests_customer_pending_idx on public.order_change_requests(customer_id,status,created_at desc);
create index if not exists order_change_requests_vendor_idx on public.order_change_requests(vendor_id,created_at desc);
create unique index if not exists order_change_requests_one_pending_per_order on public.order_change_requests(order_id) where status='pending_customer';

alter table public.order_change_requests enable row level security;
revoke all on public.order_change_requests from anon;
revoke insert,update,delete on public.order_change_requests from authenticated;
grant select on public.order_change_requests to authenticated;
drop policy if exists "Customers and vendors can read their order change requests" on public.order_change_requests;
create policy "Customers and vendors can read their order change requests"
on public.order_change_requests for select to authenticated
using (
 customer_id=(select auth.uid())
 or exists(select 1 from public.vendors v where v.id=order_change_requests.vendor_id and v.owner_id=(select auth.uid()))
);

do $$
begin
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='order_change_requests') then
  alter publication supabase_realtime add table public.order_change_requests;
 end if;
end $$;

create table if not exists public.vendor_order_pickup_codes (
 order_id uuid primary key references public.orders(id) on delete cascade,
 vendor_id uuid not null references public.vendors(id) on delete cascade,
 rider_id uuid not null references public.riders(id) on delete cascade,
 code text not null,
 failed_attempts integer not null default 0,
 locked_until timestamptz,
 created_at timestamptz not null default now(),
 verified_at timestamptz
);
alter table public.vendor_order_pickup_codes enable row level security;
revoke all on public.vendor_order_pickup_codes from anon,authenticated;

CREATE OR REPLACE FUNCTION public.block_order_progress_with_pending_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if old.has_pending_change is true
     and new.status::text is distinct from old.status::text
     and current_setting('quickeats.internal_financial_write',true) is distinct from 'order_change' then
    raise exception 'Wait for the customer to respond to the item-change request before moving this order forward.';
  end if;
  return new;
end;
$function$


CREATE OR REPLACE FUNCTION public.create_vendor_order_pickup_code()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.rider_id is not null
     and (tg_op = 'INSERT' or old.rider_id is distinct from new.rider_id) then
    insert into public.vendor_order_pickup_codes(order_id,vendor_id,rider_id,code)
    values (new.id,new.vendor_id,new.rider_id,lpad((floor(random()*900000)::int+100000)::text,6,'0'))
    on conflict (order_id) do update
      set vendor_id=excluded.vendor_id,
          rider_id=excluded.rider_id,
          code=excluded.code,
          failed_attempts=0,
          locked_until=null,
          verified_at=null,
          created_at=now();
  end if;
  return new;
end;
$function$


CREATE OR REPLACE FUNCTION public.customer_respond_order_change_request(p_request_id uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_request public.order_change_requests%rowtype;
  v_order public.orders%rowtype;
  v_vendor_owner uuid;
  v_item jsonb;
  v_item_id text;
  v_qty integer;
  v_gross numeric(12,2);
  v_commission numeric(12,2);
  v_vendor_debit numeric(12,2);
  v_vendor_tx uuid;
  v_refund_id uuid;
  v_reference text;
  v_rows integer;
  v_action text := lower(trim(coalesce(p_action,'')));
  v_refund_total numeric(12,2);
begin
  if auth.uid() is null then raise exception 'Please sign in to respond to this order change.'; end if;
  if v_action not in ('continue','cancel') then raise exception 'Choose continue or cancel.'; end if;

  select * into v_request from public.order_change_requests where id=p_request_id for update;
  if not found or v_request.customer_id<>auth.uid() then raise exception 'Order change request not found.'; end if;
  if v_request.status<>'pending_customer' then
    return jsonb_build_object('success',false,'status',v_request.status,'message','This request has already been answered.');
  end if;
  if v_request.expires_at<=now() then
    -- No response before the deadline: default to full cancellation and wallet refund.
    v_action:='cancel';
    update public.order_change_requests set expires_at=now()+interval '1 minute',updated_at=now() where id=v_request.id;
  end if;

  select * into v_order from public.orders where id=v_request.order_id and customer_id=auth.uid() for update;
  if not found then raise exception 'Order not found.'; end if;
  if v_order.status::text in ('cancelled','delivered','picked_up','on_the_way','arrived_at_customer') then
    raise exception 'This order can no longer be changed.';
  end if;

  if v_action='continue' and v_request.change_type='full_cancel' then
    raise exception 'All items are unavailable. This order must be cancelled.';
  end if;

  perform set_config('quickeats.internal_financial_write','order_change',true);

  if lower(coalesce(v_order.payment_status,''))='paid' and v_request.refund_amount>0 then
    -- The existing vendor refund ledger is reused so vendor earnings and commission
    -- are reversed exactly once. Normalize menu_item_id to id for legacy refund RPC compatibility.
    update public.orders
      set items=(
        select coalesce(jsonb_agg(
          case when value ? 'id' then value else value || jsonb_build_object('id',coalesce(value->>'menu_item_id',value->>'id')) end
          order by ordinality
        ),'[]'::jsonb)
        from jsonb_array_elements(v_order.items) with ordinality
      )
    where id=v_order.id;

    for v_item in select value from jsonb_array_elements(v_request.missing_items)
    loop
      v_item_id := v_item->>'item_id';
      v_qty := (v_item->>'quantity')::integer;
      select (value->>'line_total')::numeric into v_gross
      from jsonb_array_elements(v_order.items) where coalesce(value->>'id',value->>'menu_item_id')=v_item_id limit 1;
      v_gross := coalesce(v_gross, (v_item->>'unit_price')::numeric*v_qty);
      -- These requests happen before delivery. The vendor has not earned this
      -- missing-item revenue yet, so reduce the order subtotal and let the normal
      -- delivered-order commission calculation pay only the remaining items.
      v_commission := 0;
      v_vendor_debit := 0;
      v_reference := 'ORDER-CHANGE:'||v_request.id::text||':'||v_item_id;

      insert into public.order_refunds(
        order_id,vendor_id,item_id,item_name,quantity,amount,amount_kobo,
        payment_reference,reason,status,idempotency_key,created_by,
        vendor_debit,commission_reversed,provider_status,provider_response,
        wallet_adjusted_at
      ) values (
        v_order.id,v_order.vendor_id,v_item_id,coalesce(v_item->>'name','Item'),v_qty,v_gross,
        round(v_gross*100)::bigint,coalesce(v_order.payment_reference,'WALLET-ORDER:'||v_order.id::text),
        'Customer accepted missing item change: '||v_request.reason,'processed',v_reference,
        v_request.created_by,0,0,'processed',
        jsonb_build_object('refund_method','zenzora_wallet','change_request_id',v_request.id),
        now()
      ) on conflict(idempotency_key) do nothing;

    end loop;

    v_reference := 'ORDER-CHANGE-WALLET:'||v_request.id::text;
    insert into public.customer_wallets(user_id,balance)
      values(v_order.customer_id,0) on conflict(user_id) do nothing;
    insert into public.customer_wallet_transactions(user_id,transaction_type,amount,reference,description,metadata)
      values(v_order.customer_id,'credit',v_request.refund_amount,v_reference,
        case when v_action='cancel' then 'Full order cancellation refund' else 'Partial refund for missing item(s)' end,
        jsonb_build_object('order_id',v_order.id,'order_change_request_id',v_request.id))
      on conflict(reference) do nothing;
    get diagnostics v_rows = row_count;
    if v_rows=1 then
      update public.customer_wallets set balance=balance+v_request.refund_amount,updated_at=now()
      where user_id=v_order.customer_id;
    end if;
  end if;

  if v_action='cancel' then
    update public.orders set
      status='cancelled',
      cancelled_at=coalesce(cancelled_at,now()),
      cancel_reason='Customer cancelled after vendor reported missing item(s).',
      has_pending_change=false,
      refunded_amount=coalesce(refunded_amount,0)+v_request.refund_amount,
      is_partially_refunded=false,
      updated_at=now()
    where id=v_order.id;
    update public.order_change_requests set status='cancelled_full',responded_at=now(),updated_at=now() where id=v_request.id;
  else
    update public.orders set
      items=v_request.remaining_items,
      total=v_request.remaining_total,
      discount_amount=greatest(0,coalesce(discount_amount,0)-v_request.discount_refund),
      commission_amount=greatest(0,coalesce(commission_amount,0)-(
        select coalesce(sum(commission_reversed),0) from public.order_refunds
        where order_id=v_order.id and idempotency_key like 'ORDER-CHANGE:'||v_request.id::text||':%'
      )),
      vendor_net=greatest(0,coalesce(vendor_net,0)-(
        select coalesce(sum(vendor_debit),0) from public.order_refunds
        where order_id=v_order.id and idempotency_key like 'ORDER-CHANGE:'||v_request.id::text||':%'
      )),
      status=case when status='new' then 'preparing'::public.order_status_enum else status end,
      has_pending_change=false,
      refunded_amount=coalesce(refunded_amount,0)+v_request.refund_amount,
      is_partially_refunded=true,
      updated_at=now()
    where id=v_order.id;
    update public.order_change_requests set status='accepted_partial',responded_at=now(),updated_at=now() where id=v_request.id;
  end if;

  insert into public.customer_notifications(customer_id,title,message,notification_type,related_order_id)
  values(
    v_order.customer_id,
    case when v_action='cancel' then 'Order cancelled and refund credited' else 'Order updated and refund credited' end,
    case when v_request.refund_amount>0
      then '₦'||to_char(v_request.refund_amount,'FM999,999,990.00')||' has been credited to your Zenzora Wallet.'
      else 'Your order has been updated. No payment had been captured for this order.'
    end,
    'refund_completed',
    v_order.id
  );

  return jsonb_build_object(
    'success',true,
    'status',case when v_action='cancel' then 'cancelled_full' else 'accepted_partial' end,
    'refund_amount',v_request.refund_amount,
    'message',case when v_action='cancel' then 'Order cancelled. Refund credited to your Zenzora Wallet.' else 'Order continues with the remaining items. Refund credited to your Zenzora Wallet.' end
  );
end;
$function$


CREATE OR REPLACE FUNCTION public.customer_respond_order_change_request_v2(p_request_id uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_request public.order_change_requests%rowtype;
  v_order public.orders%rowtype;
  v_line jsonb;
  v_choice jsonb;
  v_replacement jsonb;
  v_new_items jsonb:='[]'::jsonb;
  v_item_id text;
  v_qty integer;
  v_menu public.menu_items%rowtype;
  v_action text:=lower(trim(coalesce(p_action,'')));
  v_result jsonb;
begin
  if v_action in ('continue','cancel') then
    v_result:=public.customer_respond_order_change_request(p_request_id,v_action);
    if coalesce(v_result->>'success','false')='true' and v_result->>'status'='cancelled_full' then
      perform set_config('quickeats.internal_financial_write','order_change',true);
      update public.orders set vendor_net=0,commission_amount=0 where id=(
        select order_id from public.order_change_requests where id=p_request_id and customer_id=auth.uid()
      );
    end if;
    return v_result;
  end if;

  if v_action<>'replace' then raise exception 'Choose replace, continue, or cancel.'; end if;
  if auth.uid() is null then raise exception 'Please sign in to choose a replacement.'; end if;

  select * into v_request from public.order_change_requests
  where id=p_request_id and customer_id=auth.uid() for update;
  if not found then raise exception 'Order change request not found.'; end if;
  if v_request.status<>'pending_customer' then
    return jsonb_build_object('success',false,'status',v_request.status,'message','This request has already been answered.');
  end if;
  if v_request.expires_at<=now() then
    v_result:=public.customer_respond_order_change_request(p_request_id,'cancel');
    if coalesce(v_result->>'success','false')='true' and v_result->>'status'='cancelled_full' then
      perform set_config('quickeats.internal_financial_write','order_change',true);
      update public.orders set vendor_net=0,commission_amount=0 where id=v_request.order_id;
    end if;
    return v_result;
  end if;
  if jsonb_array_length(coalesce(v_request.replacement_options,'[]'::jsonb))<>jsonb_array_length(v_request.missing_items) then
    raise exception 'The vendor has not provided a replacement for every missing item. Choose continue or cancel instead.';
  end if;

  select * into v_order from public.orders
  where id=v_request.order_id and customer_id=auth.uid() for update;
  if not found then raise exception 'Order not found.'; end if;
  if v_order.status::text in ('cancelled','delivered','picked_up','on_the_way','arrived_at_customer') then
    raise exception 'This order can no longer be changed.';
  end if;

  for v_line in select value from jsonb_array_elements(v_order.items)
  loop
    v_item_id:=coalesce(v_line->>'id',v_line->>'menu_item_id');
    v_choice:=null;
    select value into v_choice from jsonb_array_elements(v_request.replacement_options)
    where value->>'item_id'=v_item_id limit 1;
    if v_choice is null then
      v_new_items:=v_new_items||jsonb_build_array(v_line);
    else
      v_replacement:=v_choice->'replacement_item';
      v_qty:=(v_choice->>'quantity')::integer;
      select * into v_menu from public.menu_items
      where id=(v_replacement->>'id')::uuid and vendor_id=v_request.vendor_id
        and in_stock=true and (stock_pause_until is null or stock_pause_until<=now());
      if not found then raise exception 'A replacement item is no longer available. Ask the vendor to send a new option.'; end if;
      if v_menu.price<>(v_replacement->>'price')::numeric then
        raise exception 'A replacement price changed. Ask the vendor to send a new option.';
      end if;
      v_new_items:=v_new_items||jsonb_build_array(jsonb_build_object(
        'id',v_menu.id,'menu_item_id',v_menu.id,'name',v_menu.name,
        'quantity',v_qty,'qty',v_qty,'price',v_menu.price,'unit_price',v_menu.price,
        'line_total',round(v_menu.price*v_qty,2),'image_url',v_menu.image_url
      ));
    end if;
  end loop;

  perform set_config('quickeats.internal_financial_write','order_change',true);
  update public.orders set items=v_new_items,
    status=case when status='new' then 'preparing'::public.order_status_enum else status end,
    has_pending_change=false,updated_at=now()
  where id=v_order.id;
  update public.order_change_requests set status='replacement_accepted',responded_at=now(),updated_at=now()
  where id=v_request.id;
  insert into public.customer_notifications(customer_id,title,message,notification_type,related_order_id)
  values(v_order.customer_id,'Replacement confirmed','The vendor replacement has been added to your order. Your order will continue with no price change.','order_change_replaced',v_order.id);
  return jsonb_build_object('success',true,'status','replacement_accepted','refund_amount',0,
    'message','Replacement accepted. Your order continues at the same price.');
end;
$function$


CREATE OR REPLACE FUNCTION public.expire_pending_order_change_requests()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_request record;
  v_previous_sub text;
  v_previous_claims text;
  v_result jsonb;
  v_count integer:=0;
begin
  v_previous_sub:=current_setting('request.jwt.claim.sub',true);
  v_previous_claims:=current_setting('request.jwt.claims',true);
  for v_request in
    select id,customer_id
    from public.order_change_requests
    where status='pending_customer' and expires_at<=now()
    order by expires_at
    for update skip locked
    limit 100
  loop
    perform set_config('request.jwt.claim.sub',v_request.customer_id::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',v_request.customer_id::text,'role','authenticated')::text,true);
    update public.order_change_requests set expires_at=now()+interval '1 minute',updated_at=now()
    where id=v_request.id and status='pending_customer';
    v_result:=public.customer_respond_order_change_request_v2(v_request.id,'cancel');
    if coalesce(v_result->>'success','false')='true' then v_count:=v_count+1; end if;
  end loop;
  perform set_config('request.jwt.claim.sub',coalesce(v_previous_sub,''),true);
  perform set_config('request.jwt.claims',coalesce(v_previous_claims,''),true);
  return v_count;
exception when others then
  perform set_config('request.jwt.claim.sub',coalesce(v_previous_sub,''),true);
  perform set_config('request.jwt.claims',coalesce(v_previous_claims,''),true);
  raise;
end;
$function$


CREATE OR REPLACE FUNCTION public.guard_quickeats_sensitive_updates()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
begin
  if current_setting('quickeats.internal_financial_write', true) = 'order_change'
     and tg_table_name in ('orders','vendor_wallets','vendor_transactions') then
    return new;
  end if;

  if tg_table_name = 'wallets'
     and current_setting('quickeats.internal_financial_write', true) = 'delivery_payout' then
    return new;
  end if;

  if auth.uid() is not null and not public.is_admin() then
    if tg_table_name = 'orders' then
      if current_setting('quickeats.internal_order_accept', true) = 'rider_accept' then
        if new.vendor_id is distinct from old.vendor_id
          or new.total is distinct from old.total
          or new.delivery_fee is distinct from old.delivery_fee
          or new.commission_rate is distinct from old.commission_rate
          or new.commission_amount is distinct from old.commission_amount
          or new.vendor_net is distinct from old.vendor_net
          or new.payment_status is distinct from old.payment_status
          or new.payment_reference is distinct from old.payment_reference
          or new.payment_paid_at is distinct from old.payment_paid_at
          or new.pickup_code is distinct from old.pickup_code
          or new.delivery_code is distinct from old.delivery_code
          or new.customer_id is distinct from old.customer_id
          or new.has_pending_change is distinct from old.has_pending_change
          or new.refunded_amount is distinct from old.refunded_amount
          or new.is_partially_refunded is distinct from old.is_partially_refunded then
          raise exception 'Rider acceptance may only assign the rider and advance the order status' using errcode = '42501';
        end if;
      else
        if new.vendor_id is distinct from old.vendor_id
          or new.rider_id is distinct from old.rider_id
          or new.total is distinct from old.total
          or new.delivery_fee is distinct from old.delivery_fee
          or new.commission_rate is distinct from old.commission_rate
          or new.commission_amount is distinct from old.commission_amount
          or new.vendor_net is distinct from old.vendor_net
          or new.payment_status is distinct from old.payment_status
          or new.payment_reference is distinct from old.payment_reference
          or new.payment_paid_at is distinct from old.payment_paid_at
          or new.pickup_code is distinct from old.pickup_code
          or new.delivery_code is distinct from old.delivery_code
          or new.customer_id is distinct from old.customer_id
          or new.has_pending_change is distinct from old.has_pending_change
          or new.refunded_amount is distinct from old.refunded_amount
          or new.is_partially_refunded is distinct from old.is_partially_refunded then
          raise exception 'Protected order and payment fields require a trusted server action' using errcode = '42501';
        end if;
      end if;
    elsif tg_table_name = 'wallets' then
      if new.available_balance is distinct from old.available_balance
        or new.pending_balance is distinct from old.pending_balance then
        raise exception 'Wallet balances can only be changed by trusted server actions' using errcode = '42501';
      end if;
    elsif tg_table_name = 'vendor_wallets' then
      if new.available_balance is distinct from old.available_balance
        or new.total_earned is distinct from old.total_earned
        or new.total_commission is distinct from old.total_commission then
        raise exception 'Vendor wallet balances can only be changed by trusted server actions' using errcode = '42501';
      end if;
    elsif tg_table_name = 'transactions' or tg_table_name = 'vendor_transactions' then
      raise exception 'Financial ledger records can only be changed by trusted server actions' using errcode = '42501';
    elsif tg_table_name = 'withdrawal_requests' then
      if new.status is distinct from old.status or new.paid_at is distinct from old.paid_at then
        raise exception 'Withdrawal status can only be changed by an administrator' using errcode = '42501';
      end if;
    elsif tg_table_name = 'quickeats_admin_users' then
      raise exception 'Administrator access can only be changed by a trusted server action' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$function$


CREATE OR REPLACE FUNCTION public.rider_verify_vendor_pickup_code(p_order_id uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_rider public.riders%rowtype;
  v_code public.vendor_order_pickup_codes%rowtype;
  v_order public.orders%rowtype;
begin
  if auth.uid() is null then raise exception 'Rider login required.'; end if;
  select * into v_rider from public.riders
  where user_id=auth.uid() and approval_status='approved' limit 1;
  if not found then raise exception 'Approved rider account required.'; end if;
  select * into v_order from public.orders
  where id=p_order_id and rider_id=v_rider.id for update;
  if not found then raise exception 'This order is not assigned to your rider account.'; end if;
  if v_order.status::text not in ('ready_for_pickup','ready_for_rider','rider_accepted','arrived_pickup','accepted','arrived_at_vendor') then
    raise exception 'This order is not waiting for pickup.';
  end if;
  select * into v_code from public.vendor_order_pickup_codes where order_id=p_order_id for update;
  if not found then raise exception 'Vendor handover code has not been generated.'; end if;
  if v_code.locked_until is not null and v_code.locked_until>now() then
    raise exception 'Too many incorrect attempts. Try again later.';
  end if;
  if trim(coalesce(p_code,''))<>v_code.code then
    update public.vendor_order_pickup_codes set
      failed_attempts=failed_attempts+1,
      locked_until=case when failed_attempts+1>=5 then now()+interval '10 minutes' else locked_until end
    where order_id=p_order_id;
    raise exception 'Incorrect vendor handover code.';
  end if;
  update public.vendor_order_pickup_codes set verified_at=now(),failed_attempts=0,locked_until=null
  where order_id=p_order_id;
  update public.orders set status='picked_up',picked_up_at=coalesce(picked_up_at,now()),updated_at=now()
  where id=p_order_id;
  return jsonb_build_object('success',true,'message','Vendor handover code verified. Order collected.');
end;
$function$


CREATE OR REPLACE FUNCTION public.vendor_get_order_pickup_code(p_order_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order public.orders%rowtype;
  v_code text;
begin
  if auth.uid() is null then raise exception 'Vendor login required.'; end if;
  select o.* into v_order
  from public.orders o join public.vendors v on v.id=o.vendor_id
  where o.id=p_order_id and v.owner_id=auth.uid()
  for update of o;
  if not found then raise exception 'Order not found for this vendor.'; end if;
  if v_order.rider_id is null or v_order.status::text not in
    ('ready_for_pickup','ready_for_rider','rider_accepted','arrived_pickup','accepted','arrived_at_vendor') then
    raise exception 'A rider must be assigned before the handover code is available.';
  end if;
  insert into public.vendor_order_pickup_codes(order_id,vendor_id,rider_id,code)
  values(v_order.id,v_order.vendor_id,v_order.rider_id,lpad((floor(random()*900000)::int+100000)::text,6,'0'))
  on conflict(order_id) do nothing;
  select code into v_code from public.vendor_order_pickup_codes
  where order_id=v_order.id and rider_id=v_order.rider_id;
  if v_code is null then raise exception 'Pickup handover code is unavailable.'; end if;
  return v_code;
end;
$function$


CREATE OR REPLACE FUNCTION public.vendor_submit_order_change_request(p_order_id uuid, p_missing_items jsonb, p_reason text)
 RETURNS order_change_requests
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order public.orders%rowtype;
  v_vendor_owner uuid;
  v_missing jsonb := '[]'::jsonb;
  v_remaining jsonb := '[]'::jsonb;
  v_req jsonb;
  v_line jsonb;
  v_item_id text;
  v_name text;
  v_qty integer;
  v_line_qty integer;
  v_price numeric(12,2);
  v_gross numeric(12,2) := 0;
  v_discount numeric(12,2) := 0;
  v_refund numeric(12,2) := 0;
  v_remaining_total numeric(12,2);
  v_remaining_discount numeric(12,2);
  v_new_qty integer;
  v_found boolean;
  v_change_type text;
  v_result public.order_change_requests%rowtype;
  v_missing_ids text[] := '{}';
begin
  if auth.uid() is null then raise exception 'Vendor login required.'; end if;
  if jsonb_typeof(p_missing_items)<>'array' or jsonb_array_length(p_missing_items)=0 then
    raise exception 'Select at least one missing item.';
  end if;
  if length(trim(coalesce(p_reason,'')))<3 or length(trim(p_reason))>120 then
    raise exception 'Choose a valid reason for the missing item.';
  end if;

  select o.* into v_order
  from public.orders o
  join public.vendors v on v.id=o.vendor_id
  where o.id=p_order_id and v.owner_id=auth.uid()
  for update of o;
  if not found then raise exception 'Order not found for this vendor.'; end if;
  if v_order.status::text in ('cancelled','delivered','picked_up','on_the_way','arrived_at_customer') then
    raise exception 'This order has already progressed too far to change.';
  end if;
  if v_order.has_pending_change then raise exception 'A customer decision is already pending for this order.'; end if;
  if jsonb_typeof(v_order.items)<>'array' then raise exception 'This order has no item list.'; end if;

  for v_req in select value from jsonb_array_elements(p_missing_items)
  loop
    v_item_id := trim(coalesce(v_req->>'item_id',v_req->>'id',v_req->>'menu_item_id',''));
    v_qty := coalesce(nullif(v_req->>'quantity','')::integer,0);
    if v_item_id='' or v_qty<1 then raise exception 'Each missing item needs a valid item and quantity.'; end if;
    if v_item_id=any(v_missing_ids) then raise exception 'The same item was selected more than once.'; end if;
    v_missing_ids := array_append(v_missing_ids,v_item_id);
    v_found := false;
    for v_line in select value from jsonb_array_elements(v_order.items)
    loop
      if coalesce(v_line->>'id',v_line->>'menu_item_id')=v_item_id then
        v_found := true;
        v_line_qty := greatest(1,coalesce(nullif(v_line->>'quantity','')::integer,nullif(v_line->>'qty','')::integer,1));
        v_price := coalesce(nullif(v_line->>'unit_price','')::numeric,nullif(v_line->>'price','')::numeric,nullif(v_line->>'line_total','')::numeric/v_line_qty);
        v_name := coalesce(v_line->>'name',v_line->>'item_name','Item');
        exit;
      end if;
    end loop;
    if not v_found then raise exception 'A selected item does not belong to this order.'; end if;
    if v_qty>v_line_qty then raise exception 'Selected quantity exceeds the ordered quantity for %.',v_name; end if;
    if v_price is null or v_price<=0 then raise exception 'A valid saved price is missing for %.',v_name; end if;
    v_gross := v_gross + (v_price*v_qty);
    v_missing := v_missing || jsonb_build_array(jsonb_build_object(
      'item_id',v_item_id,'id',v_item_id,'name',v_name,'quantity',v_qty,'unit_price',v_price,'line_total',round(v_price*v_qty,2)
    ));
  end loop;

  for v_line in select value from jsonb_array_elements(v_order.items)
  loop
    v_item_id := coalesce(v_line->>'id',v_line->>'menu_item_id');
    v_req := null;
    select value into v_req from jsonb_array_elements(v_missing) where value->>'item_id'=v_item_id limit 1;
    if v_req is null then
      v_remaining := v_remaining || jsonb_build_array(v_line);
    else
      v_line_qty := greatest(1,coalesce(nullif(v_line->>'quantity','')::integer,nullif(v_line->>'qty','')::integer,1));
      v_new_qty := v_line_qty - (v_req->>'quantity')::integer;
      if v_new_qty>0 then
        v_remaining := v_remaining || jsonb_build_array(
          (v_line - 'quantity' - 'qty' - 'line_total')
          || jsonb_build_object(
            case when v_line ? 'quantity' then 'quantity' else 'qty' end,v_new_qty,
            'line_total',round(coalesce(nullif(v_line->>'unit_price','')::numeric,nullif(v_line->>'price','')::numeric,0)*v_new_qty,2)
          )
        );
      end if;
    end if;
  end loop;

  if jsonb_array_length(v_remaining)=0 then
    v_change_type := 'full_cancel';
    v_remaining_total := 0;
    v_discount := coalesce(v_order.discount_amount,0);
    v_refund := case when lower(coalesce(v_order.payment_status,''))='paid'
      then greatest(0,coalesce(v_order.total,0)-coalesce(v_order.discount_amount,0)+coalesce(v_order.delivery_fee,0))
      else 0 end;
    v_remaining_discount := 0;
  else
    v_change_type := 'partial_refund';
    v_remaining_total := greatest(0,coalesce(v_order.total,0)-v_gross);
    v_discount := case when coalesce(v_order.total,0)>0
      then round(coalesce(v_order.discount_amount,0)*least(1,v_gross/v_order.total),2) else 0 end;
    v_remaining_discount := greatest(0,coalesce(v_order.discount_amount,0)-v_discount);
    v_refund := case when lower(coalesce(v_order.payment_status,''))='paid'
      then greatest(0,v_gross-v_discount) else 0 end;
  end if;

  insert into public.order_change_requests(
    order_id,vendor_id,customer_id,change_type,missing_items,remaining_items,reason,
    original_total,remaining_total,refund_amount,discount_refund,created_by
  ) values (
    v_order.id,v_order.vendor_id,v_order.customer_id,v_change_type,v_missing,v_remaining,
    trim(p_reason),coalesce(v_order.total,0),v_remaining_total,v_refund,v_discount,auth.uid()
  ) returning * into v_result;

  perform set_config('quickeats.internal_financial_write','order_change',true);
  update public.orders set has_pending_change=true,updated_at=now() where id=v_order.id;
  insert into public.customer_notifications(customer_id,title,message,notification_type,related_order_id)
  values(
    v_order.customer_id,
    'Action needed: an item is unavailable',
    'Your vendor reported an unavailable item in order '||coalesce(v_order.order_number,'')||'. Open Zenzora to choose how to continue. You have 5 minutes to respond.',
    'order_change_request',
    v_order.id
  );
  return v_result;
end;
$function$


CREATE OR REPLACE FUNCTION public.vendor_submit_order_change_request(p_order_id uuid, p_missing_items jsonb, p_reason text, p_replacement_options jsonb)
 RETURNS order_change_requests
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order public.orders%rowtype;
  v_req jsonb;
  v_item_id text;
  v_qty integer;
  v_order_qty integer;
  v_refunded_qty integer;
  v_found boolean;
  v_request public.order_change_requests%rowtype;
  v_choice jsonb;
  v_missing jsonb;
  v_replacement_id uuid;
  v_menu public.menu_items%rowtype;
  v_options jsonb := '[]'::jsonb;
  v_seen text[] := '{}';
begin
  if auth.uid() is null then raise exception 'Vendor login required.'; end if;
  if jsonb_typeof(p_missing_items)<>'array' or jsonb_array_length(p_missing_items)=0 then
    raise exception 'Select at least one missing item.';
  end if;
  if jsonb_typeof(p_replacement_options)<>'array' then
    raise exception 'Replacement options must be a list.';
  end if;

  select o.* into v_order
  from public.orders o
  join public.vendors v on v.id=o.vendor_id
  where o.id=p_order_id and v.owner_id=auth.uid()
  for update of o;
  if not found then raise exception 'Order not found for this vendor.'; end if;

  for v_req in select value from jsonb_array_elements(p_missing_items)
  loop
    v_item_id:=trim(coalesce(v_req->>'item_id',v_req->>'id',v_req->>'menu_item_id',''));
    v_qty:=coalesce(nullif(v_req->>'quantity','')::integer,0);
    v_found:=false;
    for v_req in select value from jsonb_array_elements(v_order.items)
    loop
      if coalesce(v_req->>'id',v_req->>'menu_item_id')=v_item_id then
        v_found:=true;
        v_order_qty:=greatest(1,coalesce(nullif(v_req->>'quantity','')::integer,nullif(v_req->>'qty','')::integer,1));
        exit;
      end if;
    end loop;
    if not v_found or v_qty<>v_order_qty then
      raise exception 'For this request, select the full quantity of each missing item.';
    end if;
    select coalesce(sum(quantity),0)::integer into v_refunded_qty
    from public.order_refunds
    where order_id=p_order_id
      and item_id=v_item_id
      and status not in ('failed','cancelled')
      and idempotency_key not like 'ORDER-CHANGE:%';
    if v_qty>v_order_qty-coalesce(v_refunded_qty,0) then
      raise exception 'Some of this item quantity has already been refunded.';
    end if;
  end loop;

  v_request:=public.vendor_submit_order_change_request(p_order_id,p_missing_items,p_reason);

  for v_choice in select value from jsonb_array_elements(p_replacement_options)
  loop
    v_item_id:=trim(coalesce(v_choice->>'item_id',''));
    begin
      v_replacement_id:=(v_choice->>'replacement_menu_item_id')::uuid;
    exception when others then
      raise exception 'Choose a valid replacement item.';
    end;
    if v_item_id='' or v_item_id=any(v_seen) then
      raise exception 'Each replacement must refer to one selected missing item.';
    end if;
    v_seen:=array_append(v_seen,v_item_id);

    select value into v_missing from jsonb_array_elements(v_request.missing_items)
    where value->>'item_id'=v_item_id limit 1;
    if v_missing is null then raise exception 'A replacement was selected for an item that is not marked missing.'; end if;

    select * into v_menu from public.menu_items
    where id=v_replacement_id and vendor_id=v_request.vendor_id
      and in_stock=true and (stock_pause_until is null or stock_pause_until<=now());
    if not found then raise exception 'One selected replacement is no longer available.'; end if;
    if v_menu.price<>(v_missing->>'unit_price')::numeric then
      raise exception 'Replacement items must have the same price. Choose another item or send the refund option.';
    end if;

    v_options:=v_options||jsonb_build_array(jsonb_build_object(
      'item_id',v_item_id,'quantity',(v_missing->>'quantity')::integer,
      'replacement_item',jsonb_build_object('id',v_menu.id,'menu_item_id',v_menu.id,
        'name',v_menu.name,'price',v_menu.price,'unit_price',v_menu.price,'image_url',v_menu.image_url)
    ));
  end loop;

  update public.order_change_requests set replacement_options=v_options,updated_at=now()
  where id=v_request.id returning * into v_request;
  return v_request;
end;
$function$



drop trigger if exists trg_create_vendor_order_pickup_code on public.orders;
create trigger trg_create_vendor_order_pickup_code after insert or update of rider_id on public.orders
for each row execute function public.create_vendor_order_pickup_code();

drop trigger if exists trg_block_order_progress_with_pending_change on public.orders;
create trigger trg_block_order_progress_with_pending_change before update of status on public.orders
for each row execute function public.block_order_progress_with_pending_change();

revoke all on function public.vendor_submit_order_change_request(uuid,jsonb,text) from public,anon,authenticated;
revoke all on function public.vendor_submit_order_change_request(uuid,jsonb,text,jsonb) from public,anon;
grant execute on function public.vendor_submit_order_change_request(uuid,jsonb,text,jsonb) to authenticated;
revoke all on function public.customer_respond_order_change_request(uuid,text) from public,anon,authenticated;
revoke all on function public.customer_respond_order_change_request_v2(uuid,text) from public,anon;
grant execute on function public.customer_respond_order_change_request_v2(uuid,text) to authenticated;
revoke all on function public.vendor_get_order_pickup_code(uuid) from public,anon;
grant execute on function public.vendor_get_order_pickup_code(uuid) to authenticated;
revoke all on function public.rider_verify_vendor_pickup_code(uuid,text) from public,anon;
grant execute on function public.rider_verify_vendor_pickup_code(uuid,text) to authenticated;
revoke all on function public.expire_pending_order_change_requests() from public,anon,authenticated;
grant execute on function public.expire_pending_order_change_requests() to service_role;

do $$
begin
 if not exists(select 1 from cron.job where jobname='zenzora-expire-order-change-requests') then
  perform cron.schedule('zenzora-expire-order-change-requests','* * * * *','select public.expire_pending_order_change_requests();');
 end if;
end $$;


-- Post-delivery missing-item reports: customer has 30 minutes to report;
-- vendor has 10 minutes to approve/dispute, then the scheduled job auto-approves.
alter table public.order_change_requests drop constraint if exists order_change_requests_status_check;
alter table public.order_change_requests add constraint order_change_requests_status_check
 check (status in ('pending_customer','accepted_partial','cancelled_full','rejected','expired','replacement_requested','replacement_accepted','pending_vendor','approved_refund','denied'));
create unique index if not exists order_change_requests_one_pending_vendor_report_per_order
 on public.order_change_requests(order_id) where status='pending_vendor';

CREATE OR REPLACE FUNCTION public.customer_report_missing_items(p_order_id uuid, p_missing_items jsonb, p_reason text)
 RETURNS order_change_requests
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_order public.orders%rowtype;
 v_req jsonb;
 v_line jsonb;
 v_item_id text;
 v_qty integer;
 v_line_qty integer;
 v_refunded_qty integer;
 v_price numeric(12,2);
 v_name text;
 v_gross numeric(12,2):=0;
 v_discount numeric(12,2):=0;
 v_refund numeric(12,2):=0;
 v_missing jsonb:='[]'::jsonb;
 v_seen text[]:='{}';
 v_result public.order_change_requests%rowtype;
begin
 if auth.uid() is null then raise exception 'Please sign in to report a missing item.'; end if;
 if jsonb_typeof(p_missing_items)<>'array' or jsonb_array_length(p_missing_items)=0 then
  raise exception 'Select at least one item that was missing from your delivery.';
 end if;
 if length(trim(coalesce(p_reason,'')))<3 or length(trim(p_reason))>120 then
  raise exception 'Choose a valid reason.';
 end if;

 select * into v_order from public.orders
 where id=p_order_id and customer_id=auth.uid()
 for update;
 if not found then raise exception 'Order not found.'; end if;
 if v_order.status::text<>'delivered' or v_order.delivered_at is null or v_order.delivered_at<now()-interval '30 minutes' then
  raise exception 'Missing-item reports are available only within 30 minutes after delivery.';
 end if;
 if lower(coalesce(v_order.payment_status,''))<>'paid' then
  raise exception 'This order has no captured payment to refund.';
 end if;
 if exists(select 1 from public.order_change_requests where order_id=p_order_id and status='pending_vendor') then
  raise exception 'A missing-item report is already waiting for this order.';
 end if;

 for v_req in select value from jsonb_array_elements(p_missing_items)
 loop
  v_item_id:=trim(coalesce(v_req->>'item_id',v_req->>'id',v_req->>'menu_item_id',''));
  v_qty:=coalesce(nullif(v_req->>'quantity','')::integer,0);
  if v_item_id='' or v_qty<1 then raise exception 'Each report item needs a valid item and quantity.'; end if;
  if v_item_id=any(v_seen) then raise exception 'The same item was selected more than once.'; end if;
  v_seen:=array_append(v_seen,v_item_id);

  select value into v_line from jsonb_array_elements(v_order.items)
   where coalesce(value->>'id',value->>'menu_item_id')=v_item_id limit 1;
  if v_line is null then raise exception 'A selected item does not belong to this delivered order.'; end if;
  v_line_qty:=greatest(1,coalesce(nullif(v_line->>'quantity','')::integer,nullif(v_line->>'qty','')::integer,1));
  v_price:=coalesce(nullif(v_line->>'unit_price','')::numeric,nullif(v_line->>'price','')::numeric,nullif(v_line->>'line_total','')::numeric/v_line_qty);
  v_name:=coalesce(v_line->>'name',v_line->>'item_name','Item');
  if v_price is null or v_price<=0 then raise exception 'A valid saved price is missing for %.',v_name; end if;

  select coalesce(sum(quantity),0)::integer into v_refunded_qty
  from public.order_refunds
  where order_id=p_order_id and item_id=v_item_id
    and status not in ('failed','cancelled')
    and idempotency_key not like 'ORDER-CHANGE:%';
  if v_qty>v_line_qty-coalesce(v_refunded_qty,0) then
   raise exception 'Some of this item quantity has already been refunded.';
  end if;

  v_gross:=v_gross+(v_price*v_qty);
  v_missing:=v_missing||jsonb_build_array(jsonb_build_object(
   'item_id',v_item_id,'id',v_item_id,'name',v_name,'quantity',v_qty,
   'unit_price',v_price,'line_total',round(v_price*v_qty,2)
  ));
 end loop;

 v_discount:=case when coalesce(v_order.total,0)>0
  then round(coalesce(v_order.discount_amount,0)*least(1,v_gross/v_order.total),2) else 0 end;
 v_refund:=greatest(0,v_gross-v_discount);

 insert into public.order_change_requests(
  order_id,vendor_id,customer_id,change_type,missing_items,remaining_items,
  replacement_options,reason,original_total,remaining_total,refund_amount,
  discount_refund,status,expires_at,created_by
 ) values (
  v_order.id,v_order.vendor_id,v_order.customer_id,'partial_refund',v_missing,
  coalesce(v_order.items,'[]'::jsonb),'[]'::jsonb,trim(p_reason),
  coalesce(v_order.total,0),coalesce(v_order.total,0),v_refund,v_discount,
  'pending_vendor',now()+interval '10 minutes',auth.uid()
 ) returning * into v_result;

 insert into public.customer_notifications(customer_id,title,message,notification_type,related_order_id)
 values(v_order.customer_id,'Missing-item report received',
  'Your missing-item report has been sent to the vendor. If the vendor does not respond within 10 minutes, the refund will be credited automatically.',
  'missing_item_report',v_order.id);
 return v_result;
end;
$function$


CREATE OR REPLACE FUNCTION public.expire_pending_order_change_requests()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_request record;
 v_previous_sub text;
 v_previous_claims text;
 v_result jsonb;
 v_count integer:=0;
begin
 v_previous_sub:=current_setting('request.jwt.claim.sub',true);
 v_previous_claims:=current_setting('request.jwt.claims',true);

 for v_request in
  select id,customer_id as actor_id,'customer_cancel'::text as task
  from public.order_change_requests
  where status='pending_customer' and expires_at<=now()
  order by expires_at for update skip locked limit 100
 loop
  perform set_config('request.jwt.claim.sub',v_request.actor_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_request.actor_id::text,'role','authenticated')::text,true);
  update public.order_change_requests set expires_at=now()+interval '1 minute',updated_at=now()
  where id=v_request.id and status='pending_customer';
  v_result:=public.customer_respond_order_change_request_v2(v_request.id,'cancel');
  if coalesce(v_result->>'success','false')='true' then v_count:=v_count+1; end if;
 end loop;

 for v_request in
  select r.id,v.owner_id as actor_id
  from public.order_change_requests r
  join public.vendors v on v.id=r.vendor_id
  where r.status='pending_vendor' and r.expires_at<=now()
  order by r.expires_at for update of r skip locked limit 100
 loop
  perform set_config('request.jwt.claim.sub',v_request.actor_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_request.actor_id::text,'role','authenticated')::text,true);
  v_result:=public.vendor_respond_missing_item_report(v_request.id,'approve');
  if coalesce(v_result->>'success','false')='true' then v_count:=v_count+1; end if;
 end loop;

 perform set_config('request.jwt.claim.sub',coalesce(v_previous_sub,''),true);
 perform set_config('request.jwt.claims',coalesce(v_previous_claims,''),true);
 return v_count;
exception when others then
 perform set_config('request.jwt.claim.sub',coalesce(v_previous_sub,''),true);
 perform set_config('request.jwt.claims',coalesce(v_previous_claims,''),true);
 raise;
end;
$function$


CREATE OR REPLACE FUNCTION public.vendor_respond_missing_item_report(p_request_id uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_request public.order_change_requests%rowtype;
 v_order public.orders%rowtype;
 v_vendor_owner uuid;
 v_action text:=lower(trim(coalesce(p_action,'')));
 v_item jsonb;
 v_item_id text;
 v_qty integer;
 v_gross numeric(12,2);
 v_commission numeric(12,2);
 v_vendor_debit numeric(12,2);
 v_commission_left numeric(12,2);
 v_total_commission numeric(12,2):=0;
 v_total_vendor_debit numeric(12,2):=0;
 v_tx uuid;
 v_reference text;
 v_rows integer;
begin
 if auth.uid() is null then raise exception 'Vendor login required.'; end if;
 if v_action not in ('approve','deny') then raise exception 'Choose approve or deny.'; end if;

 select r.* into v_request
 from public.order_change_requests r
 join public.vendors v on v.id=r.vendor_id
 where r.id=p_request_id and v.owner_id=auth.uid()
 for update of r;
 if not found then raise exception 'Missing-item report not found for this vendor.'; end if;
 if v_request.status<>'pending_vendor' then
  return jsonb_build_object('success',false,'status',v_request.status,'message','This report has already been resolved.');
 end if;
 if v_request.expires_at<=now() then v_action:='approve'; end if;

 select * into v_order from public.orders where id=v_request.order_id for update;
 if not found or v_order.status::text<>'delivered' then raise exception 'This delivered order is no longer eligible for a missing-item report.'; end if;

 if v_action='deny' then
  update public.order_change_requests set status='denied',responded_at=now(),updated_at=now() where id=v_request.id;
  insert into public.customer_notifications(customer_id,title,message,notification_type,related_order_id)
  values(v_order.customer_id,'Missing-item report disputed',
   'The vendor has disputed your missing-item report. Please contact Zenzora Support if you still need help.',
   'missing_item_report_disputed',v_order.id);
  return jsonb_build_object('success',true,'status','denied','message','Report disputed. The customer has been notified.');
 end if;

 perform set_config('quickeats.internal_financial_write','order_change',true);
 v_commission_left:=coalesce(v_order.commission_amount,0);

 for v_item in select value from jsonb_array_elements(v_request.missing_items)
 loop
  v_item_id:=v_item->>'item_id';
  v_qty:=(v_item->>'quantity')::integer;
  v_gross:=(v_item->>'line_total')::numeric;
  v_commission:=case when coalesce(v_order.total,0)>0
   then least(v_commission_left,round(v_gross*coalesce(v_order.commission_amount,0)/v_order.total,2))
   else 0 end;
  v_commission_left:=greatest(0,v_commission_left-v_commission);
  v_vendor_debit:=greatest(0,v_gross-v_commission);
  v_reference:='POST-DELIVERY-REPORT:'||v_request.id::text||':'||v_item_id;

  insert into public.vendor_transactions(vendor_id,order_id,type,gross,commission,amount,note)
  values(v_order.vendor_id,v_order.id,'refund',-v_gross,-v_commission,-v_vendor_debit,
   'Approved missing-item report · '||coalesce(v_item->>'name','Item'))
  returning id into v_tx;

  insert into public.order_refunds(
   order_id,vendor_id,item_id,item_name,quantity,amount,amount_kobo,
   payment_reference,reason,status,idempotency_key,created_by,
   vendor_debit,commission_reversed,provider_status,provider_response,
   wallet_adjusted_at,vendor_transaction_id
  ) values (
   v_order.id,v_order.vendor_id,v_item_id,coalesce(v_item->>'name','Item'),v_qty,v_gross,
   round(v_gross*100)::bigint,coalesce(v_order.payment_reference,'WALLET-ORDER:'||v_order.id::text),
   'Customer missing-item report approved: '||v_request.reason,'processed',v_reference,
   auth.uid(),v_vendor_debit,v_commission,'processed',
   jsonb_build_object('refund_method','zenzora_wallet','order_change_request_id',v_request.id),
   now(),v_tx
  ) on conflict(idempotency_key) do nothing;

  get diagnostics v_rows=row_count;
  if v_rows=1 then
   insert into public.vendor_wallets(vendor_id,available_balance,total_earned,total_commission,updated_at)
   values(v_order.vendor_id,-v_vendor_debit,-v_vendor_debit,-v_commission,now())
   on conflict(vendor_id) do update set
    available_balance=public.vendor_wallets.available_balance-v_vendor_debit,
    total_earned=public.vendor_wallets.total_earned-v_vendor_debit,
    total_commission=greatest(0,public.vendor_wallets.total_commission-v_commission),
    updated_at=now();
   update public.platform_earnings set commission=greatest(0,commission-v_commission) where order_id=v_order.id;
   v_total_commission:=v_total_commission+v_commission;
   v_total_vendor_debit:=v_total_vendor_debit+v_vendor_debit;
  end if;
 end loop;

 insert into public.customer_wallets(user_id,balance) values(v_order.customer_id,0)
 on conflict(user_id) do nothing;
 insert into public.customer_wallet_transactions(user_id,transaction_type,amount,reference,description,metadata)
 values(v_order.customer_id,'credit',v_request.refund_amount,
  'POST-DELIVERY-REPORT-WALLET:'||v_request.id::text,
  'Missing-item refund approved by vendor',
  jsonb_build_object('order_id',v_order.id,'order_change_request_id',v_request.id))
 on conflict(reference) do nothing;
 get diagnostics v_rows=row_count;
 if v_rows=1 then
  update public.customer_wallets set balance=balance+v_request.refund_amount,updated_at=now()
  where user_id=v_order.customer_id;
 end if;

 update public.orders set
  commission_amount=greatest(0,coalesce(commission_amount,0)-v_total_commission),
  vendor_net=greatest(0,coalesce(vendor_net,0)-v_total_vendor_debit),
  refunded_amount=coalesce(refunded_amount,0)+v_request.refund_amount,
  is_partially_refunded=true,
  updated_at=now()
 where id=v_order.id;

 update public.order_change_requests set status='approved_refund',responded_at=now(),updated_at=now()
 where id=v_request.id;
 insert into public.customer_notifications(customer_id,title,message,notification_type,related_order_id)
 values(v_order.customer_id,'Missing-item refund approved',
  '₦'||to_char(v_request.refund_amount,'FM999,999,990.00')||' has been credited to your Zenzora Wallet.',
  'refund_completed',v_order.id);
 return jsonb_build_object('success',true,'status','approved_refund','refund_amount',v_request.refund_amount,
  'message','Missing-item refund approved and credited to the customer wallet.');
end;
$function$


revoke all on function public.customer_report_missing_items(uuid,jsonb,text) from public,anon;
grant execute on function public.customer_report_missing_items(uuid,jsonb,text) to authenticated;
revoke all on function public.vendor_respond_missing_item_report(uuid,text) from public,anon;
grant execute on function public.vendor_respond_missing_item_report(uuid,text) to authenticated;
revoke all on function public.expire_pending_order_change_requests() from public,anon,authenticated;
grant execute on function public.expire_pending_order_change_requests() to service_role;
