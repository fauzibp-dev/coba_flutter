BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='90s';
-- Web checkout on the shared Android store, cart, stock and order records.

CREATE FUNCTION kkmp_ops.lock_cart() RETURNS void LANGUAGE sql SET search_path=pg_catalog AS $$
 SELECT pg_advisory_xact_lock(hashtextextended('kkmp-cart:'||auth.uid()::text,0));
$$;

CREATE FUNCTION kkmp_ops.lock_checkout_inventory() RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
BEGIN
 PERFORM i.id
 FROM public.carts c JOIN public.cart_items ci ON ci.cart_id=c.id
 JOIN public.inventory i ON i.product_id=ci.product_id AND i.variant_id IS NOT DISTINCT FROM ci.variant_id
 WHERE c.user_id=auth.uid() ORDER BY i.id FOR UPDATE OF i;
END $$;

CREATE OR REPLACE FUNCTION public.add_to_cart(p_product_id uuid, p_variant_id uuid, p_quantity integer DEFAULT 1)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_cart uuid;
  v_stock int;
  v_existing int := 0;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  PERFORM kkmp_ops.lock_cart();
  if p_quantity < 1 or p_quantity > 99 then raise exception 'Invalid quantity'; end if;
  if not exists(select 1 from public.products where id=p_product_id and status='active') then
    raise exception 'Product unavailable';
  end if;
  if p_variant_id is not null and not exists(
    select 1 from public.product_variants
    where id=p_variant_id and product_id=p_product_id and is_active
  ) then raise exception 'Variant unavailable'; end if;

  select available_qty into v_stock
  from public.inventory
  where product_id=p_product_id
    and ((p_variant_id is null and variant_id is null) or variant_id=p_variant_id)
  for update;
  if v_stock is null then raise exception 'Stock not found'; end if;

  insert into public.carts(user_id)
  values(auth.uid())
  on conflict(user_id) do update set updated_at=now()
  returning id into v_cart;

  select quantity into v_existing
  from public.cart_items
  where cart_id=v_cart and product_id=p_product_id
    and ((p_variant_id is null and variant_id is null) or variant_id=p_variant_id)
  limit 1;
  v_existing := coalesce(v_existing,0);
  if v_existing + p_quantity > v_stock then raise exception 'Stock not enough'; end if;

  if p_variant_id is null then
    insert into public.cart_items(cart_id,product_id,variant_id,quantity)
    values(v_cart,p_product_id,null,p_quantity)
    on conflict (cart_id,product_id) where variant_id is null
    do update set quantity=public.cart_items.quantity + excluded.quantity, updated_at=now();
  else
    insert into public.cart_items(cart_id,product_id,variant_id,quantity)
    values(v_cart,p_product_id,p_variant_id,p_quantity)
    on conflict (cart_id,variant_id) where variant_id is not null
    do update set quantity=public.cart_items.quantity + excluded.quantity, updated_at=now();
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_cart_quantity(p_item_id uuid, p_quantity integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_item public.cart_items%rowtype;
  v_stock int;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  PERFORM kkmp_ops.lock_cart();
  if p_quantity < 0 or p_quantity > 99 then raise exception 'Invalid quantity'; end if;

  select ci.* into v_item
  from public.cart_items ci
  join public.carts c on c.id=ci.cart_id
  where ci.id=p_item_id and c.user_id=auth.uid()
  for update of ci;
  if v_item.id is null then raise exception 'Cart item not found'; end if;

  if p_quantity = 0 then
    delete from public.cart_items where id=v_item.id;
    return;
  end if;

  select available_qty into v_stock
  from public.inventory
  where product_id=v_item.product_id
    and ((v_item.variant_id is null and variant_id is null) or variant_id=v_item.variant_id)
  for update;
  if coalesce(v_stock,0) < p_quantity then raise exception 'Stock not enough'; end if;

  update public.cart_items set quantity=p_quantity, updated_at=now() where id=v_item.id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_checkout_v2(p_address_id uuid, p_payment_method text, p_shipping_method text, p_voucher_code text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_client_request_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
 v_quote jsonb; v_cart uuid; v_store uuid; v_order uuid; v_order_number text; v_payment uuid; v_due timestamptz; r record;
 v_inventory uuid; v_campaign uuid; v_campaign_variant uuid; v_campaign_price numeric; v_price numeric; v_base numeric;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
  PERFORM kkmp_ops.lock_cart();
  PERFORM kkmp_ops.lock_checkout_inventory();
 if p_payment_method not in ('cod','manual_transfer') then raise exception 'Unsupported payment method'; end if;
 if p_client_request_id is not null then
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':'||p_client_request_id::text,0));
  select id into v_order from public.orders where user_id=auth.uid() and client_request_id=p_client_request_id;
  if v_order is not null then return v_order; end if;
 end if;
 v_quote:=public.quote_checkout_v2(p_address_id,p_shipping_method,p_voucher_code);
 v_store:=(v_quote->>'store_id')::uuid;
 select id into v_cart from public.carts where user_id=auth.uid();
 if p_payment_method='manual_transfer' then
  select now()+make_interval(mins=>coalesce(manual_payment_timeout_minutes,120)) into v_due from public.store_settings where store_id=v_store;
  v_due:=coalesce(v_due,now()+interval '2 hours');
 end if;
 v_order_number:='SM-'||to_char(now(),'YYYYMMDD')||'-'||lpad(nextval('public.order_number_seq')::text,6,'0');
 insert into public.orders(order_number,user_id,store_id,status,payment_status,payment_method,shipping_method,subtotal,discount_amount,shipping_cost,total_amount,voucher_id,address_snapshot,customer_notes,client_request_id,payment_due_at,reservation_expires_at)
 select v_order_number,auth.uid(),v_store,'pending_payment','pending',p_payment_method,p_shipping_method,
  (v_quote->>'subtotal')::numeric,(v_quote->>'discount')::numeric,(v_quote->>'shipping')::numeric,(v_quote->>'total')::numeric,
  nullif(v_quote->>'voucher_id','')::uuid,(select to_jsonb(a.*) from public.addresses a where a.id=p_address_id and a.user_id=auth.uid()),p_notes,p_client_request_id,v_due,v_due
 returning id into v_order;

 for r in
  select ci.*,p.name product_name,p.sku product_sku,p.price base_price,pv.name variant_name,pv.sku variant_sku,pv.price_override
  from public.cart_items ci join public.products p on p.id=ci.product_id left join public.product_variants pv on pv.id=ci.variant_id where ci.cart_id=v_cart
 loop
  select i.id into v_inventory from public.inventory i where i.product_id=r.product_id and ((r.variant_id is null and i.variant_id is null) or i.variant_id=r.variant_id) for update;
  if v_inventory is null or (select available_qty from public.inventory where id=v_inventory)<r.quantity then raise exception 'Stock not enough for %',r.product_name; end if;

  v_base:=coalesce(r.price_override,r.base_price);
  v_price:=v_base; v_campaign:=null; v_campaign_variant:=null; v_campaign_price:=null;
  select cp.promo_price,cp.campaign_id,cp.variant_id into v_campaign_price,v_campaign,v_campaign_variant
  from public.campaign_products cp join public.campaigns c on c.id=cp.campaign_id
  where cp.product_id=r.product_id and (cp.variant_id is null or cp.variant_id=r.variant_id) and cp.promo_price is not null
    and c.status='active' and c.starts_at<=now() and (c.ends_at is null or c.ends_at>=now())
    and (cp.quota is null or cp.sold_qty+r.quantity<=cp.quota)
    and (
      cp.per_user_limit is null or
      coalesce((
        select sum(oi.quantity)
        from public.order_items oi
        join public.orders o on o.id=oi.order_id
        where o.user_id=auth.uid()
          and o.status not in ('cancelled','refunded')
          and oi.campaign_id=cp.campaign_id
          and oi.product_id=cp.product_id
          and (cp.variant_id is null or oi.campaign_variant_id=cp.variant_id)
      ),0)+r.quantity<=cp.per_user_limit
    )
  order by c.priority desc,cp.variant_id is not null desc,cp.promo_price asc limit 1 for update of cp;

  if v_campaign_price is not null and v_campaign_price <= v_base then
    v_price:=v_campaign_price;
  else
    v_campaign:=null; v_campaign_variant:=null;
  end if;

  insert into public.order_items(order_id,product_id,variant_id,product_name,variant_name,sku,unit_price,quantity,subtotal,original_unit_price,campaign_id,campaign_variant_id)
  values(v_order,r.product_id,r.variant_id,r.product_name,r.variant_name,coalesce(r.variant_sku,r.product_sku),v_price,r.quantity,v_price*r.quantity,v_base,v_campaign,v_campaign_variant);
  update public.inventory set available_qty=available_qty-r.quantity,reserved_qty=reserved_qty+case when p_payment_method='manual_transfer' then r.quantity else 0 end where id=v_inventory;
  insert into public.inventory_reservations(order_id,product_id,variant_id,quantity,status,expires_at)
  values(v_order,r.product_id,r.variant_id,r.quantity,case when p_payment_method='manual_transfer' then 'active' else 'committed' end,v_due);
  insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id)
  values(v_store,r.product_id,r.variant_id,case when p_payment_method='manual_transfer' then 'reservation' else 'sale' end,-r.quantity,case when p_payment_method='manual_transfer' then 'Checkout reservation' else 'COD sale' end,v_order,auth.uid());
  if v_campaign is not null then
    update public.campaign_products
      set sold_qty=sold_qty+r.quantity
      where campaign_id=v_campaign and product_id=r.product_id
        and ((v_campaign_variant is null and variant_id is null) or variant_id=v_campaign_variant);
  end if;
 end loop;
 insert into public.payments(order_id,method,status,amount) values(v_order,p_payment_method,'pending',(v_quote->>'total')::numeric) returning id into v_payment;
 insert into public.order_status_history(order_id,status,note,actor_id) values(v_order,'pending_payment','Order created',auth.uid());
 if nullif(v_quote->>'voucher_id','') is not null then insert into public.voucher_usages(voucher_id,user_id,order_id,discount_amount) values((v_quote->>'voucher_id')::uuid,auth.uid(),v_order,(v_quote->>'discount')::numeric); end if;
 insert into public.shipments(order_id,store_id,shipping_method,provider,status,internal_delivery_code)
 values(v_order,v_store,p_shipping_method,case when p_shipping_method='pickup' then 'store_pickup' else 'internal' end,'pending','DLV-'||upper(substr(replace(v_order::text,'-',''),1,10)));
 insert into public.shipment_events(shipment_id,status,description,actor_id)
 select id,'pending','Fulfillment created',auth.uid() from public.shipments where order_id=v_order;
 delete from public.cart_items where cart_id=v_cart;
 if p_payment_method='cod' then
  update public.orders set status='confirmed' where id=v_order;
  insert into public.order_status_history(order_id,status,note,actor_id) values(v_order,'confirmed','COD order confirmed',auth.uid());
 end if;
 return v_order;
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_checkout(p_address_id uuid, p_payment_method text, p_shipping_method text, p_voucher_code text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_client_request_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_cart uuid; v_store uuid; v_order uuid; v_order_number text;
  v_subtotal numeric(14,2):=0; v_discount numeric(14,2):=0; v_shipping numeric(14,2):=0; v_total numeric(14,2);
  v_address jsonb; v_voucher public.vouchers%rowtype; v_usage int; r record;
  v_price numeric(14,2); v_inventory_id uuid; v_available int;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  PERFORM kkmp_ops.lock_cart();
  PERFORM kkmp_ops.lock_checkout_inventory();

  if p_client_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text || ':' || p_client_request_id::text, 0));
    select id into v_order from public.orders
    where user_id=auth.uid() and client_request_id=p_client_request_id;
    if v_order is not null then return v_order; end if;
  end if;

  if p_payment_method not in ('cod','manual_transfer') then raise exception 'Unsupported payment method'; end if;
  if p_shipping_method not in ('pickup','local_delivery') then raise exception 'Unsupported shipping method'; end if;
  select id into v_cart from public.carts where user_id=auth.uid();
  if v_cart is null or not exists(select 1 from public.cart_items where cart_id=v_cart) then raise exception 'Cart is empty'; end if;
  select to_jsonb(a.*) into v_address from public.addresses a where a.id=p_address_id and a.user_id=auth.uid();
  if p_shipping_method='local_delivery' and v_address is null then raise exception 'Delivery address required'; end if;

  select p.store_id into v_store
  from public.cart_items ci join public.products p on p.id=ci.product_id
  where ci.cart_id=v_cart limit 1;
  if v_store is null then raise exception 'Cart store not found'; end if;
  if exists(select 1 from public.cart_items ci join public.products p on p.id=ci.product_id where ci.cart_id=v_cart and p.store_id<>v_store) then
    raise exception 'Multi-store checkout is not enabled yet';
  end if;

  for r in
    select ci.*, p.name product_name, p.sku product_sku, p.price base_price, p.status product_status,
           pv.name variant_name, pv.price_override, pv.is_active variant_active
    from public.cart_items ci
    join public.products p on p.id=ci.product_id
    left join public.product_variants pv on pv.id=ci.variant_id
    where ci.cart_id=v_cart
  loop
    if r.product_status<>'active' then raise exception 'A product is unavailable'; end if;
    if r.variant_id is not null and coalesce(r.variant_active,false)=false then raise exception 'A variant is unavailable'; end if;
    select i.id,i.available_qty into v_inventory_id,v_available
    from public.inventory i
    where i.product_id=r.product_id and ((r.variant_id is null and i.variant_id is null) or i.variant_id=r.variant_id)
    for update;
    if v_inventory_id is null or v_available < r.quantity then raise exception 'Stock not enough for %',r.product_name; end if;
    v_price := coalesce(r.price_override,r.base_price);
    v_subtotal := v_subtotal + (v_price*r.quantity);
  end loop;

  if p_voucher_code is not null and btrim(p_voucher_code)<>'' then
    select * into v_voucher from public.vouchers
    where store_id=v_store and upper(code)=upper(btrim(p_voucher_code)) and is_active
      and starts_at<=now() and (ends_at is null or ends_at>=now()) limit 1;
    if v_voucher.id is null then raise exception 'Voucher invalid or expired'; end if;
    if v_subtotal < v_voucher.minimum_purchase then raise exception 'Minimum purchase not reached'; end if;
    if v_voucher.usage_limit is not null and (select count(*) from public.voucher_usages where voucher_id=v_voucher.id)>=v_voucher.usage_limit then raise exception 'Voucher quota exhausted'; end if;
    select count(*) into v_usage from public.voucher_usages where voucher_id=v_voucher.id and user_id=auth.uid();
    if v_usage>=v_voucher.usage_per_user then raise exception 'Voucher usage limit reached'; end if;
    if v_voucher.discount_type='fixed' then v_discount:=least(v_subtotal,v_voucher.discount_value); else v_discount:=v_subtotal*(v_voucher.discount_value/100); end if;
    if v_voucher.maximum_discount is not null then v_discount:=least(v_discount,v_voucher.maximum_discount); end if;
  end if;

  v_shipping := case when p_shipping_method='pickup' then 0 else 5000 end;
  v_total := greatest(0,v_subtotal-v_discount+v_shipping);
  v_order_number := 'SM-'||to_char(now(),'YYYYMMDD')||'-'||lpad(nextval('public.order_number_seq')::text,6,'0');

  insert into public.orders(order_number,user_id,store_id,status,payment_status,payment_method,shipping_method,subtotal,discount_amount,shipping_cost,total_amount,voucher_id,address_snapshot,customer_notes,client_request_id)
  values(v_order_number,auth.uid(),v_store,'pending_payment','pending',p_payment_method,p_shipping_method,v_subtotal,v_discount,v_shipping,v_total,v_voucher.id,v_address,p_notes,p_client_request_id)
  returning id into v_order;

  for r in
    select ci.*, p.name product_name, p.sku product_sku, p.price base_price, pv.name variant_name, pv.price_override
    from public.cart_items ci join public.products p on p.id=ci.product_id left join public.product_variants pv on pv.id=ci.variant_id
    where ci.cart_id=v_cart
  loop
    v_price:=coalesce(r.price_override,r.base_price);
    insert into public.order_items(order_id,product_id,variant_id,product_name,variant_name,sku,unit_price,quantity,subtotal)
    values(v_order,r.product_id,r.variant_id,r.product_name,r.variant_name,r.product_sku,v_price,r.quantity,v_price*r.quantity);
    update public.inventory set available_qty=available_qty-r.quantity,reserved_qty=reserved_qty+r.quantity
    where product_id=r.product_id and ((r.variant_id is null and variant_id is null) or variant_id=r.variant_id);
    insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id)
    values(v_store,r.product_id,r.variant_id,'reservation',-r.quantity,'Checkout reservation',v_order,auth.uid());
  end loop;

  insert into public.payments(order_id,method,status,amount) values(v_order,p_payment_method,'pending',v_total);
  insert into public.order_status_history(order_id,status,note,actor_id) values(v_order,'pending_payment','Order created',auth.uid());
  if v_voucher.id is not null then insert into public.voucher_usages(voucher_id,user_id,order_id,discount_amount) values(v_voucher.id,auth.uid(),v_order,v_discount); end if;
  delete from public.cart_items where cart_id=v_cart;

  if p_payment_method='cod' then
    update public.orders set status='confirmed' where id=v_order;
    update public.inventory i set reserved_qty=greatest(0,i.reserved_qty-oi.quantity)
    from public.order_items oi where oi.order_id=v_order and i.product_id=oi.product_id and ((oi.variant_id is null and i.variant_id is null) or i.variant_id=oi.variant_id);
    insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id)
    select v_store,product_id,variant_id,'sale',-quantity,'COD order confirmed',v_order,auth.uid() from public.order_items where order_id=v_order;
    insert into public.order_status_history(order_id,status,note,actor_id) values(v_order,'confirmed','COD order confirmed',auth.uid());
  end if;
  return v_order;
end;
$function$;

CREATE OR REPLACE FUNCTION public.expire_unpaid_orders()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o record; r record; v_count int:=0;
begin
 if auth.uid() is not null and not public.is_platform_super_admin() then raise exception 'Not authorized'; end if;
 for o in select * from public.orders where payment_method='manual_transfer' and status='pending_payment' and payment_status='pending' and payment_due_at is not null and payment_due_at<now() for update loop
  for r in select * from public.inventory_reservations where order_id=o.id and status='active' for update loop
   update public.inventory set available_qty=available_qty+r.quantity,reserved_qty=greatest(0,reserved_qty-r.quantity) where product_id=r.product_id and ((r.variant_id is null and variant_id is null) or variant_id=r.variant_id);
   update public.inventory_reservations set status='expired',updated_at=now() where id=r.id;
   insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id) values(o.store_id,r.product_id,r.variant_id,'release',r.quantity,'Payment reservation expired',o.id);
  end loop;

  update public.orders set status='cancelled',payment_status='expired',updated_at=now() where id=o.id;
  update public.payments set status='expired',updated_at=now() where order_id=o.id;
  insert into public.order_status_history(order_id,status,note) values(o.id,'cancelled','Payment deadline expired');
  v_count:=v_count+1;
 end loop;
 return v_count;
end; $function$;

REVOKE ALL ON FUNCTION kkmp_ops.lock_cart(),kkmp_ops.lock_checkout_inventory() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.kkmp_storefront_products_v1(
 p_query text DEFAULT '',p_category uuid DEFAULT NULL,p_page integer DEFAULT 1,p_product uuid DEFAULT NULL,p_ids uuid[] DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE products jsonb;
BEGIN
 IF p_page IS NULL OR p_page NOT BETWEEN 1 AND 1000 OR length(coalesce(p_query,''))>100 OR cardinality(p_ids)>30 THEN
  RAISE EXCEPTION 'Invalid catalog query';
 END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.name,x.id),'[]'::jsonb) INTO products
 FROM (
  SELECT p.id,p.store_id,s.name AS store_name,p.category_id,c.name AS category_name,p.name,p.price,p.unit,
   nullif(p.short_description,'') AS short_description,nullif(p.description,'') AS description,
   coalesce((SELECT jsonb_agg(jsonb_build_object('image_url',g.image_url,'is_primary',g.is_primary,'sort_order',g.sort_order)
      ORDER BY g.is_primary DESC,g.sort_order,g.id) FROM public.product_images g WHERE g.product_id=p.id),'[]'::jsonb) AS product_images,
   coalesce((SELECT jsonb_agg(jsonb_build_object('id',v.id,'name',v.name,'price_override',v.price_override,'is_active',v.is_active)
      ORDER BY v.sort_order,v.id) FROM public.product_variants v WHERE v.product_id=p.id AND v.is_active),'[]'::jsonb) AS product_variants,
   coalesce((SELECT jsonb_agg(jsonb_build_object('variant_id',i.variant_id,'available_qty',least(i.available_qty,99))
      ORDER BY i.id) FROM public.inventory i WHERE i.product_id=p.id AND (
        i.variant_id IS NULL AND NOT EXISTS(SELECT 1 FROM public.product_variants v WHERE v.product_id=p.id AND v.is_active)
        OR EXISTS(SELECT 1 FROM public.product_variants v WHERE v.id=i.variant_id AND v.product_id=p.id AND v.is_active)
      )),'[]'::jsonb) AS inventory
  FROM public.products p JOIN public.stores s ON s.id=p.store_id
  LEFT JOIN public.store_settings settings ON settings.store_id=s.id
  LEFT JOIN public.categories c ON c.id=p.category_id AND c.is_active
  WHERE p.status='active' AND s.is_active AND NOT coalesce(settings.maintenance_mode,false)
   AND lower(btrim(p.name))<>'tes produk'
   AND (p_product IS NULL OR p.id=p_product)
   AND (p_ids IS NULL OR p.id=ANY(p_ids))
   AND (p_category IS NULL OR p.category_id=p_category)
   AND (coalesce(p_query,'')='' OR strpos(lower(p.name),lower(p_query))>0)
  ORDER BY p.name,p.id
  LIMIT CASE WHEN p_ids IS NOT NULL THEN 30 ELSE 25 END OFFSET (p_page-1)*24
 ) x;
 RETURN products;
END $$;

CREATE FUNCTION kkmp_ops.web_product_store(p_product uuid,p_variant uuid) RETURNS uuid
 LANGUAGE sql STABLE SET search_path=pg_catalog,public AS $$
 SELECT p.store_id FROM public.products p JOIN public.stores s ON s.id=p.store_id
 LEFT JOIN public.store_settings ss ON ss.store_id=s.id
 WHERE p.id=p_product AND p.status='active' AND s.is_active AND NOT coalesce(ss.maintenance_mode,false)
  AND lower(btrim(p.name))<>'tes produk' AND
  (CASE WHEN p_variant IS NOT NULL THEN EXISTS(SELECT 1 FROM public.product_variants v
     WHERE v.id=p_variant AND v.product_id=p.id AND v.is_active)
    ELSE NOT EXISTS(SELECT 1 FROM public.product_variants v WHERE v.product_id=p.id AND v.is_active) END);
$$;

CREATE FUNCTION public.kkmp_web_merge_cart_v1(p_request_id uuid,p_items jsonb) RETURNS uuid
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE existing uuid; cart uuid; store uuid; item record; current_qty integer; current_store uuid; count_lines integer;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 20 THEN RAISE EXCEPTION 'Invalid cart';END IF;
 PERFORM kkmp_ops.lock_cart();
 existing:=kkmp_ops.retry(p_request_id,'web_cart_merge',p_items);
 IF existing IS NOT NULL THEN RETURN existing;END IF;
 SELECT id INTO cart FROM public.carts WHERE user_id=auth.uid();
 SELECT count(*) INTO count_lines FROM public.cart_items WHERE cart_id=cart;
 SELECT p.store_id INTO current_store FROM public.cart_items ci JOIN public.products p ON p.id=ci.product_id WHERE ci.cart_id=cart LIMIT 1;
 FOR item IN SELECT * FROM jsonb_to_recordset(p_items) AS line(product_id uuid,variant_id uuid,quantity integer)
    ORDER BY product_id,variant_id LOOP
  IF item.product_id IS NULL OR item.quantity IS NULL OR item.quantity NOT BETWEEN 1 AND 99 THEN RAISE EXCEPTION 'Invalid cart quantity';END IF;
  store:=kkmp_ops.web_product_store(item.product_id,item.variant_id);
  IF store IS NULL THEN RAISE EXCEPTION 'Product or variant unavailable';END IF;
  IF current_store IS NOT NULL AND current_store<>store THEN RAISE EXCEPTION 'Cart contains another store';END IF;
  SELECT quantity INTO current_qty FROM public.cart_items ci
   WHERE ci.cart_id=cart AND ci.product_id=item.product_id AND ci.variant_id IS NOT DISTINCT FROM item.variant_id;
  IF coalesce(current_qty,0)+item.quantity>99 THEN RAISE EXCEPTION 'Invalid cart quantity';END IF;
  count_lines:=count_lines+CASE WHEN current_qty IS NULL THEN 1 ELSE 0 END;
  IF count_lines>30 THEN RAISE EXCEPTION 'Cart item limit reached';END IF;
  PERFORM public.add_to_cart(item.product_id,item.variant_id,item.quantity);
  SELECT id INTO cart FROM public.carts WHERE user_id=auth.uid();
  current_store:=store;
 END LOOP;
 PERFORM kkmp_ops.remember(p_request_id,'web_cart_merge',p_items,cart);
 RETURN cart;
END $$;

CREATE FUNCTION kkmp_ops.bank_configured(s public.store_settings) RETURNS boolean
 LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT coalesce(length(btrim(s.bank_name)) BETWEEN 1 AND 100 AND
    length(btrim(s.bank_account_name)) BETWEEN 1 AND 150 AND
    btrim(s.bank_account_number) ~ '^[0-9]{5,34}$',false);
$$;

CREATE FUNCTION public.kkmp_web_shop_options_v1(p_store_id uuid) RETURNS jsonb
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
 SELECT jsonb_build_object(
  'store_id',s.id,'store_name',s.name,'pickup_address',s.address,
  'bank_transfer',kkmp_ops.bank_configured(ss),
  'delivery_areas',coalesce((SELECT jsonb_agg(jsonb_build_object('name',z.name,'city',z.city,'district',z.district,'fee',z.fee) ORDER BY z.fee,z.name)
   FROM public.delivery_zones z WHERE z.store_id=s.id AND z.is_active AND nullif(btrim(z.city),'') IS NOT NULL),'[]'::jsonb)
 )
 FROM public.stores s LEFT JOIN public.store_settings ss ON ss.store_id=s.id
 WHERE s.id=p_store_id AND s.is_active AND NOT coalesce(ss.maintenance_mode,false);
$$;

CREATE FUNCTION kkmp_ops.web_quote_key(p_quote jsonb) RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT md5(jsonb_build_object('store',p_quote->'store_id','subtotal',round((p_quote->>'subtotal')::numeric,2),
 'discount',round((p_quote->>'discount')::numeric,2),'shipping',round((p_quote->>'shipping')::numeric,2),'total',round((p_quote->>'total')::numeric,2),
 'items',(SELECT jsonb_agg(jsonb_build_array(x->'product_id',x->'variant_id',(x->>'quantity')::integer,round((x->>'unit_price')::numeric,2))
    ORDER BY x->>'product_id',x->>'variant_id') FROM jsonb_array_elements(p_quote->'items') x))::text);
$$;

CREATE FUNCTION public.kkmp_web_quote_checkout_v1(p_address_id uuid,p_shipping_method text,p_voucher_code text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE q jsonb; shop uuid; a public.addresses%rowtype; cid uuid;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 IF p_shipping_method IS NULL OR p_shipping_method NOT IN ('pickup','local_delivery') OR length(coalesce(p_voucher_code,''))>80 THEN
  RAISE EXCEPTION 'Invalid checkout details';
 END IF;
 SELECT id INTO cid FROM public.carts WHERE user_id=auth.uid();
 IF EXISTS(SELECT 1 FROM public.cart_items ci WHERE ci.cart_id=cid AND kkmp_ops.web_product_store(ci.product_id,ci.variant_id) IS NULL)
  THEN RAISE EXCEPTION 'Product or variant unavailable';END IF;
 q:=public.quote_checkout_v2(p_address_id,p_shipping_method,p_voucher_code);
 shop:=(q->>'store_id')::uuid;
 IF p_shipping_method='local_delivery' THEN
  SELECT * INTO a FROM public.addresses WHERE id=p_address_id AND user_id=auth.uid();
  IF a.id IS NULL OR NOT EXISTS(SELECT 1 FROM public.delivery_zones z
   WHERE z.store_id=shop AND z.is_active AND lower(z.city)=lower(a.city)
    AND (z.district IS NULL OR lower(z.district)=lower(a.district))) THEN RAISE EXCEPTION 'Delivery outside service area';END IF;
 END IF;
 RETURN q||jsonb_build_object('review_key',kkmp_ops.web_quote_key(q),'options',public.kkmp_web_shop_options_v1(shop));
END $$;

CREATE TABLE kkmp_ops.web_payment_destinations(
 order_id uuid PRIMARY KEY REFERENCES public.orders(id),bank_name text NOT NULL,account_name text NOT NULL,account_number text NOT NULL
);

ALTER TABLE kkmp_ops.web_payment_destinations ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON kkmp_ops.web_payment_destinations FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.kkmp_web_place_order_v1(
 p_request_id uuid,p_review_key text,p_address_id uuid,p_shipping_method text,p_payment_method text,
 p_voucher_code text DEFAULT NULL,p_contact_name text DEFAULT NULL,p_contact_phone text DEFAULT NULL,p_notes text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE q jsonb; existing uuid; placed uuid; shop uuid; persisted jsonb; ss public.store_settings%rowtype;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 IF p_request_id IS NULL OR p_review_key IS NULL OR p_review_key !~ '^[a-f0-9]{32}$'
  OR p_payment_method IS NULL OR p_payment_method NOT IN ('cod','manual_transfer') THEN RAISE EXCEPTION 'Invalid checkout details';END IF;
 PERFORM kkmp_ops.lock_cart();
 SELECT id INTO existing FROM public.orders WHERE user_id=auth.uid() AND client_request_id=p_request_id;
 IF existing IS NOT NULL THEN RETURN existing;END IF;
 PERFORM kkmp_ops.lock_checkout_inventory();
 q:=public.kkmp_web_quote_checkout_v1(p_address_id,p_shipping_method,p_voucher_code);
 IF q->>'review_key' IS DISTINCT FROM p_review_key THEN RAISE EXCEPTION 'Checkout quote changed';END IF;
 IF p_shipping_method='pickup' AND (length(btrim(coalesce(p_contact_name,''))) NOT BETWEEN 1 AND 120
   OR coalesce(p_contact_phone,'') !~ '^\+?[0-9]{8,16}$') THEN RAISE EXCEPTION 'Pickup contact required';END IF;
 shop:=(q->>'store_id')::uuid;
 IF p_payment_method='manual_transfer' THEN
  SELECT * INTO ss FROM public.store_settings WHERE store_id=shop FOR SHARE;
  IF NOT kkmp_ops.bank_configured(ss) THEN RAISE EXCEPTION 'Bank transfer unavailable';END IF;
 END IF;
 placed:=public.create_checkout_v2(CASE WHEN p_shipping_method='pickup' THEN NULL::uuid ELSE p_address_id END,
  p_payment_method,p_shipping_method,p_voucher_code,left(p_notes,500),p_request_id);
 SELECT jsonb_build_object('store_id',o.store_id,'subtotal',o.subtotal,'shipping',o.shipping_cost,'discount',o.discount_amount,
  'total',o.total_amount,'items',(SELECT jsonb_agg(jsonb_build_object('product_id',i.product_id,'variant_id',i.variant_id,'quantity',i.quantity,'unit_price',i.unit_price))
   FROM public.order_items i WHERE i.order_id=o.id))
 INTO persisted FROM public.orders o WHERE o.id=placed AND o.user_id=auth.uid();
 IF kkmp_ops.web_quote_key(persisted) IS DISTINCT FROM p_review_key THEN RAISE EXCEPTION 'Checkout quote changed';END IF;
 IF p_shipping_method='pickup' THEN
  UPDATE public.orders SET address_snapshot=jsonb_build_object('recipient_name',btrim(p_contact_name),'phone',p_contact_phone) WHERE id=placed;
 END IF;
 IF p_payment_method='manual_transfer' THEN
  INSERT INTO kkmp_ops.web_payment_destinations(order_id,bank_name,account_name,account_number)
  VALUES(placed,btrim(ss.bank_name),btrim(ss.bank_account_name),btrim(ss.bank_account_number));
 END IF;
 RETURN placed;
END $$;

CREATE FUNCTION public.kkmp_web_payment_instructions_v1(p_order_id uuid) RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE o public.orders%rowtype; s public.store_settings%rowtype; destination kkmp_ops.web_payment_destinations%rowtype;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order_id AND user_id=auth.uid();
 IF o.id IS NULL OR o.payment_method<>'manual_transfer' OR o.payment_status<>'pending' OR o.status<>'pending_payment' THEN RETURN NULL;END IF;
 SELECT * INTO destination FROM kkmp_ops.web_payment_destinations WHERE order_id=o.id;
 IF destination.order_id IS NOT NULL THEN
  RETURN jsonb_build_object('bank_name',destination.bank_name,'account_name',destination.account_name,'account_number',destination.account_number);
 END IF;
 SELECT * INTO s FROM public.store_settings WHERE store_id=o.store_id;
 IF NOT kkmp_ops.bank_configured(s) THEN RETURN NULL;END IF;
 RETURN jsonb_build_object('bank_name',s.bank_name,'account_name',s.bank_account_name,'account_number',s.bank_account_number);
END $$;

CREATE FUNCTION public.kkmp_web_submit_payment_proof_v1(p_order_id uuid,p_proof_path text,p_bank_name text,p_payer_name text) RETURNS uuid
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE o public.orders%rowtype; existing uuid;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order_id AND user_id=auth.uid() FOR UPDATE;
 IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='42501';END IF;
 IF p_proof_path IS NULL OR split_part(p_proof_path,'/',1)<>o.user_id::text OR split_part(p_proof_path,'/',2)<>o.id::text
  OR split_part(p_proof_path,'/',3) !~ '^[a-f0-9]{64}\.(jpg|jpeg|png|webp|pdf)$' OR length(p_proof_path)<>74+length(split_part(p_proof_path,'/',3))
  OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='payment-proofs' AND name=p_proof_path)
  THEN RAISE EXCEPTION 'Payment file unavailable';END IF;
 SELECT id INTO existing FROM public.manual_payment_proofs WHERE order_id=o.id AND proof_path=p_proof_path LIMIT 1;
 IF existing IS NOT NULL THEN RETURN existing;END IF;
 IF EXISTS(SELECT 1 FROM public.manual_payment_proofs WHERE order_id=o.id AND status='pending') THEN RAISE EXCEPTION 'Payment proof awaits review';END IF;
 IF length(btrim(coalesce(p_payer_name,''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Payer name required';END IF;
 RETURN public.submit_manual_payment_proof(o.id,p_proof_path,left(p_bank_name,120),btrim(p_payer_name),o.total_amount);
END $$;

CREATE FUNCTION public.kkmp_web_store_payment_v1(p_store_id uuid,p_bank_name text,p_account_name text,p_account_number text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE b text:=nullif(btrim(p_bank_name),''); n text:=nullif(btrim(p_account_name),''); x text:=nullif(btrim(p_account_number),'');
BEGIN
 PERFORM kkmp_pos.require_manager(p_store_id);
 IF NOT EXISTS(SELECT 1 FROM public.stores WHERE id=p_store_id) THEN RAISE EXCEPTION 'Store not found';END IF;
 IF (b IS NOT NULL OR n IS NOT NULL OR x IS NOT NULL) AND
    (b IS NULL OR n IS NULL OR x IS NULL OR length(b)>100 OR length(n)>150 OR x !~ '^[0-9]{5,34}$') THEN RAISE EXCEPTION 'Invalid bank details';END IF;
 INSERT INTO public.store_settings(store_id,bank_name,bank_account_name,bank_account_number) VALUES(p_store_id,b,n,x)
 ON CONFLICT(store_id) DO UPDATE SET bank_name=b,bank_account_name=n,bank_account_number=x,updated_at=now();
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value)
 VALUES(p_store_id,auth.uid(),'web_payment_settings_saved','store',p_store_id::text,jsonb_build_object('bank_transfer',x IS NOT NULL));
END $$;

CREATE FUNCTION public.kkmp_web_delivery_zone_v1(p_store_id uuid,p_zone_id uuid,p_name text,p_city text,p_district text,p_fee numeric,p_active boolean)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE rid uuid;
BEGIN
 PERFORM kkmp_pos.require_manager(p_store_id);
 IF length(btrim(coalesce(p_name,''))) NOT BETWEEN 1 AND 150 OR length(btrim(coalesce(p_city,''))) NOT BETWEEN 1 AND 100
  OR length(coalesce(p_district,''))>100 OR p_fee IS NULL OR p_fee NOT BETWEEN 0 AND 10000000 OR p_fee<>round(p_fee,2) OR p_active IS NULL
  THEN RAISE EXCEPTION 'Invalid delivery area';END IF;
 IF p_zone_id IS NULL THEN
  INSERT INTO public.delivery_zones(store_id,name,city,district,fee,is_active)
  VALUES(p_store_id,btrim(p_name),btrim(p_city),nullif(btrim(p_district),''),p_fee,p_active) RETURNING id INTO rid;
 ELSE
  UPDATE public.delivery_zones SET name=btrim(p_name),city=btrim(p_city),district=nullif(btrim(p_district),''),fee=p_fee,is_active=p_active,updated_at=now()
  WHERE id=p_zone_id AND store_id=p_store_id RETURNING id INTO rid;
  IF rid IS NULL THEN RAISE EXCEPTION 'Delivery area not found';END IF;
 END IF;
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id)
 VALUES(p_store_id,auth.uid(),'delivery_zone_saved','delivery_zone',rid::text);
 RETURN rid;
END $$;

REVOKE ALL ON FUNCTION kkmp_ops.web_product_store(uuid,uuid),kkmp_ops.bank_configured(public.store_settings),kkmp_ops.web_quote_key(jsonb) FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.kkmp_storefront_products_v1(text,uuid,integer,uuid,uuid[]),
 public.kkmp_web_shop_options_v1(uuid),
 public.kkmp_web_merge_cart_v1(uuid,jsonb),
 public.kkmp_web_quote_checkout_v1(uuid,text,text),
 public.kkmp_web_place_order_v1(uuid,text,uuid,text,text,text,text,text,text),
 public.kkmp_web_payment_instructions_v1(uuid),
 public.kkmp_web_submit_payment_proof_v1(uuid,text,text,text),
 public.kkmp_web_store_payment_v1(uuid,text,text,text),
 public.kkmp_web_delivery_zone_v1(uuid,uuid,text,text,text,numeric,boolean) FROM PUBLIC,anon,authenticated;

GRANT EXECUTE ON FUNCTION public.kkmp_storefront_products_v1(text,uuid,integer,uuid,uuid[]),
 public.kkmp_web_shop_options_v1(uuid) TO anon,authenticated;

GRANT EXECUTE ON FUNCTION public.kkmp_web_merge_cart_v1(uuid,jsonb),
 public.kkmp_web_quote_checkout_v1(uuid,text,text),
 public.kkmp_web_place_order_v1(uuid,text,uuid,text,text,text,text,text,text),
 public.kkmp_web_payment_instructions_v1(uuid),
 public.kkmp_web_submit_payment_proof_v1(uuid,text,text,text),
 public.kkmp_web_store_payment_v1(uuid,text,text,text),
 public.kkmp_web_delivery_zone_v1(uuid,uuid,text,text,text,numeric,boolean) TO authenticated;

COMMIT;
