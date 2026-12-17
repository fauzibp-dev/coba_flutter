-- Run on an isolated copy as the database owner after installing the admin migration.
-- An exception rolls every fixture row and business operation back.
DO $verify$
<<verify>>
DECLARE
 manager uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid(); customer uuid:=gen_random_uuid();
 shop uuid:=gen_random_uuid(); other_shop uuid:=gen_random_uuid(); product uuid; inv uuid; category uuid;
 supplier uuid; purchase uuid; po_item uuid; req uuid:=gen_random_uuid(); shift uuid; sale uuid; basket jsonb;
 count_id uuid; count_item uuid; legacy_count uuid; legacy_item uuid;
 address_id uuid; order_id uuid; payment_id uuid; proof_id uuid; return_id uuid; proof_path text;
 revision uuid; default_content jsonb;
 initial_cms jsonb := public.kkmp_cms_public_v1();
BEGIN
 BEGIN
  INSERT INTO auth.users(id,email,aud,role) VALUES
   (manager,manager||'@admin-verification.invalid','authenticated','authenticated'),
   (cashier,cashier||'@admin-verification.invalid','authenticated','authenticated'),
   (customer,customer||'@admin-verification.invalid','authenticated','authenticated');
  INSERT INTO public.platform_admins(user_id) VALUES(manager);
  INSERT INTO public.stores(id,name,slug) VALUES(shop,'Fixture shop','verification-'||shop),(other_shop,'Other shop','verification-'||other_shop);
  INSERT INTO public.store_members(store_id,user_id,role) VALUES(shop,manager,'owner'),(shop,cashier,'staff');
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',manager)::text,true);

  category := public.kkmp_category_save_v1(shop,gen_random_uuid(),NULL,'Fixture category',true);
  product := public.kkmp_catalog_save_v1(shop,gen_random_uuid(),NULL,'Fixture product','','FIXTURE',5000,category,'active',false);
  UPDATE public.inventory SET available_qty=15 WHERE product_id=product RETURNING id INTO inv;
  PERFORM public.kkmp_pos_set_cost_v1(shop,product,1000);
  IF (SELECT cost_price FROM public.products WHERE id=product) IS NOT NULL THEN
   RAISE EXCEPTION 'Private cost was written to the public product row';
  END IF;

  INSERT INTO public.suppliers(store_id,name) VALUES(shop,'Fixture supplier') RETURNING id INTO supplier;
  purchase := public.kkmp_po_create_v1(shop,gen_random_uuid(),supplier);
  po_item := public.kkmp_po_add_item_v1(purchase,gen_random_uuid(),product,NULL,3,1000);
  PERFORM public.kkmp_po_order_v1(purchase);
  PERFORM public.kkmp_po_receive_v2(purchase,req,jsonb_build_array(jsonb_build_object('item_id',po_item,'quantity',3)));
  PERFORM public.kkmp_po_receive_v2(purchase,req,jsonb_build_array(jsonb_build_object('item_id',po_item,'quantity',3)));
  IF (SELECT available_qty FROM public.inventory WHERE id=inv)<>18 THEN RAISE EXCEPTION 'Duplicate PO receipt changed stock';END IF;

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',cashier)::text,true);
  IF public.kkmp_pos_catalog_v1(shop)->0->>'cost_price' IS NOT NULL THEN RAISE EXCEPTION 'Cashier saw private cost';END IF;
  BEGIN
   PERFORM public.kkmp_pos_open_v1(other_shop,0);
   RAISE EXCEPTION 'Cashier could open a shift for another store';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
   PERFORM public.kkmp_finance_journal_v1(shop,current_date,current_date);
   RAISE EXCEPTION 'Cashier could read the store ledger';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  shift := public.kkmp_pos_open_v1(shop,10000);
  basket := jsonb_build_array(jsonb_build_object('inventory_id',inv,'quantity',2));
  sale := public.kkmp_pos_sale_v1(shift,req,basket,'cash',10000,10000);
  IF public.kkmp_pos_sale_v1(shift,req,basket,'cash',10000,10000) IS DISTINCT FROM sale THEN
   RAISE EXCEPTION 'POS retry did not return the original sale';
  END IF;
  IF (SELECT available_qty FROM public.inventory WHERE id=inv)<>16 THEN RAISE EXCEPTION 'Duplicate POS sale changed stock';END IF;
  PERFORM public.kkmp_pos_expense_v1(shift,req,1000,'Fixture expense');
  PERFORM public.kkmp_pos_close_v1(shift,19000,'Fixture count');

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',customer)::text,true);
  INSERT INTO public.addresses(user_id,recipient_name,phone,province,city,district,address_line)
   VALUES(customer,'Fixture customer','000','Jawa Tengah','Surakarta','Laweyan','Fixture address') RETURNING id INTO address_id;
  PERFORM public.add_to_cart(product,NULL,2);
  order_id:=public.create_checkout_v2(address_id,'manual_transfer','pickup',NULL,'Fixture checkout',req);
  SELECT p.id INTO STRICT payment_id FROM public.payments p WHERE p.order_id=verify.order_id;
  proof_path:=customer||'/'||order_id||'/fixture.jpg';
  INSERT INTO storage.objects(bucket_id,name,owner) VALUES('payment-proofs',proof_path,customer);
  proof_id:=public.submit_manual_payment_proof(order_id,proof_path,'Fixture bank','Fixture customer',10000);
  IF (SELECT reserved_qty FROM public.inventory WHERE id=inv)<>2 THEN RAISE EXCEPTION 'Android checkout did not reserve shared inventory';END IF;

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',manager)::text,true);
  BEGIN
   PERFORM public.kkmp_web_order_status_v1(order_id,'paid','Unverified transfer');
   RAISE EXCEPTION USING ERRCODE='Z0002',MESSAGE='An unverified transfer was marked paid';
  EXCEPTION WHEN raise_exception THEN NULL;
  END;
  PERFORM public.kkmp_web_verify_payment_v1(proof_id,true,'Fixture bank receipt verified');
  IF (SELECT status FROM public.payments WHERE id=payment_id)<>'paid' THEN RAISE EXCEPTION 'Payment approval did not update payment';END IF;
  PERFORM public.kkmp_web_order_status_v1(order_id,'confirmed');
  IF (SELECT reserved_qty FROM public.inventory WHERE id=inv)<>0 THEN RAISE EXCEPTION 'Order confirmation did not clear reservations';END IF;
  PERFORM public.kkmp_web_order_status_v1(order_id,'processing');
  PERFORM public.kkmp_web_order_status_v1(order_id,'ready_to_ship');
  PERFORM public.kkmp_web_order_status_v1(order_id,'shipped');
  PERFORM public.kkmp_web_order_status_v1(order_id,'delivered');
  PERFORM public.kkmp_web_order_status_v1(order_id,'completed');
  IF NOT EXISTS(SELECT 1 FROM kkmp_finance.postings WHERE source_id=order_id AND event_type='completion' AND credit='sales') THEN
   RAISE EXCEPTION 'Android order was missing from the ledger';
  END IF;

  INSERT INTO public.returns(order_id,user_id,reason) VALUES(order_id,customer,'Fixture return') RETURNING id INTO return_id;
  PERFORM public.kkmp_web_return_status_v1(return_id,'approved','Fixture return approved');
  PERFORM public.kkmp_web_return_status_v1(return_id,'item_received','Fixture item received');
  PERFORM public.kkmp_web_return_status_v1(return_id,'refunded','Fixture transfer returned');
  IF (SELECT available_qty FROM public.inventory WHERE id=inv)<>16 THEN RAISE EXCEPTION 'Return did not restore the correct stock';END IF;

  count_id:=public.kkmp_stocktake_create_v2(shop,gen_random_uuid(),'Fixture count');
  SELECT id INTO STRICT count_item FROM public.stocktake_items WHERE stocktake_id=count_id;
  PERFORM public.kkmp_stocktake_count_v2(count_item,17);
  BEGIN
   PERFORM public.complete_stocktake(count_id);
   RAISE EXCEPTION USING ERRCODE='Z0002',MESSAGE='Legacy operation completed a physical stocktake';
  EXCEPTION WHEN raise_exception THEN NULL;
  END;
  PERFORM public.kkmp_stocktake_complete_v2(count_id);
  IF (SELECT available_qty FROM public.inventory WHERE id=inv)<>17 THEN RAISE EXCEPTION 'Physical count was not recorded';END IF;
  INSERT INTO public.stocktakes(store_id,status,created_by) VALUES(shop,'counting',manager) RETURNING id INTO legacy_count;
  INSERT INTO public.stocktake_items(stocktake_id,product_id,system_qty) VALUES(legacy_count,product,17) RETURNING id INTO legacy_item;
  PERFORM public.kkmp_stocktake_count_v2(legacy_item,17);
  PERFORM public.kkmp_stocktake_complete_v2(legacy_count);
  IF (SELECT status FROM public.stocktakes WHERE id=legacy_count)<>'completed' THEN RAISE EXCEPTION 'Android stocktake could not be finished on web';END IF;

  SELECT jsonb_object_agg(k,'Fixture') INTO default_content FROM unnest(ARRAY['eyebrow','title','description','about','vision','mission','services','contact','hours']) AS k;
  revision:=public.kkmp_cms_save_v1(default_content);
  IF public.kkmp_cms_public_v1() IS DISTINCT FROM initial_cms THEN RAISE EXCEPTION 'A CMS draft changed published content';END IF;
  PERFORM public.kkmp_cms_publish_v1(revision);
  IF public.kkmp_cms_public_v1()->>'title' IS DISTINCT FROM 'Fixture' THEN RAISE EXCEPTION 'Published revision was not visible';END IF;
  IF has_function_privilege('anon','public.kkmp_pos_open_v1(uuid,numeric)','EXECUTE')
     OR has_function_privilege('anon','public.kkmp_cms_save_v1(jsonb)','EXECUTE')
     OR has_schema_privilege('authenticated','kkmp_pos','USAGE') THEN
   RAISE EXCEPTION 'Private admin routines are exposed outside their access boundary';
  END IF;
  RAISE EXCEPTION USING ERRCODE='Z0001',MESSAGE='Roll back fixtures';
 EXCEPTION WHEN SQLSTATE 'Z0001' THEN
  RAISE NOTICE 'Verified access, POS idempotency, checkout, payment, order, procurement, return, stocktake and publication.';
 END;
END;
$verify$;
