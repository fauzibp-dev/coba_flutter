-- Run only on an isolated copy after the storefront migration.
-- The successful path raises a caught exception to roll back every fixture.
DO $storefront_test$
<<flow>>
DECLARE
 manager uuid:=gen_random_uuid(); shopper uuid:=gen_random_uuid(); stranger uuid:=gen_random_uuid();
 shop uuid:=gen_random_uuid(); product uuid; inv uuid; item uuid; order_id uuid; pending_transfer uuid;
 address_id uuid; other_address uuid; proof uuid; file_path text; request_id uuid:=gen_random_uuid(); review jsonb;
 purchase jsonb; initial_count integer; after_count integer;
BEGIN
 BEGIN
  INSERT INTO auth.users(id,email,aud,role) VALUES
   (manager,manager||'@shop-verification.invalid','authenticated','authenticated'),
   (shopper,shopper||'@shop-verification.invalid','authenticated','authenticated'),
   (stranger,stranger||'@shop-verification.invalid','authenticated','authenticated');
  INSERT INTO public.stores(id,name,slug,address) VALUES(shop,'Fixture Shop','web-shop-'||shop,'Fixture shop address');
  INSERT INTO public.store_members(store_id,user_id,role) VALUES(shop,manager,'owner');
  INSERT INTO public.products(store_id,name,slug,price,status) VALUES(shop,'Fixture rice','fixture-rice',15000,'active') RETURNING id INTO product;
  INSERT INTO public.inventory(product_id,available_qty,reserved_qty) VALUES(product,12,0) RETURNING id INTO inv;
  purchase:=public.kkmp_storefront_products_v1(p_product=>product)->0;
  IF purchase->>'name' IS DISTINCT FROM 'Fixture rice' OR purchase?'cost_price' OR purchase->'inventory'->0?'reserved_qty' THEN
   RAISE EXCEPTION 'Public product projection is invalid';
  END IF;
  IF has_function_privilege('anon','public.kkmp_web_place_order_v1(uuid,text,uuid,text,text,text,text,text,text)','EXECUTE')
   OR has_function_privilege('anon','public.kkmp_web_payment_instructions_v1(uuid)','EXECUTE')
   OR has_table_privilege('authenticated','kkmp_ops.web_payment_destinations','SELECT') THEN
   RAISE EXCEPTION 'Private checkout data can be accessed without its intended permissions';
  END IF;

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',shopper)::text,true);
  PERFORM public.add_to_cart(product,NULL,1);
  purchase:=jsonb_build_array(jsonb_build_object('product_id',product,'variant_id',NULL,'quantity',1));
  PERFORM public.kkmp_web_merge_cart_v1(request_id,purchase);
  PERFORM public.kkmp_web_merge_cart_v1(request_id,purchase);
  SELECT ci.id INTO STRICT item FROM public.cart_items ci JOIN public.carts c ON c.id=ci.cart_id WHERE c.user_id=shopper;
  IF (SELECT quantity FROM public.cart_items WHERE id=item)<>2 THEN RAISE EXCEPTION 'Guest merge replay changed the Android cart twice';END IF;
  review:=public.kkmp_web_quote_checkout_v1(NULL,'pickup');
  IF (review->>'total')::numeric<>30000 OR review->'options'->>'bank_transfer'<>'false' THEN
   RAISE EXCEPTION 'The quote has incorrect totals or advertises an unconfigured bank';
  END IF;
  PERFORM public.set_cart_quantity(item,3);
  BEGIN
   PERFORM public.kkmp_web_place_order_v1(request_id,review->>'review_key',NULL,'pickup','cod',NULL,'Fixture contact','080000000000',NULL);
   RAISE EXCEPTION USING ERRCODE='Z0002',MESSAGE='A stale review placed an order';
  EXCEPTION WHEN raise_exception THEN
   IF SQLERRM<>'Checkout quote changed' THEN RAISE;END IF;
  END;
  review:=public.kkmp_web_quote_checkout_v1(NULL,'pickup');
  order_id:=public.kkmp_web_place_order_v1(request_id,review->>'review_key',NULL,'pickup','cod',NULL,'Fixture contact','080000000000',NULL);
  IF public.kkmp_web_place_order_v1(request_id,review->>'review_key',NULL,'pickup','cod',NULL,'Fixture contact','080000000000',NULL) IS DISTINCT FROM order_id
   OR (SELECT available_qty FROM public.inventory WHERE id=inv)<>9
   OR (SELECT status FROM public.orders WHERE id=order_id)<>'confirmed'
   OR (SELECT address_snapshot->>'recipient_name' FROM public.orders WHERE id=order_id)<>'Fixture contact' THEN
   RAISE EXCEPTION 'COD checkout or its retry did not preserve stock, order state, and pickup contact';
  END IF;

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',stranger)::text,true);
  IF public.kkmp_web_payment_instructions_v1(order_id) IS NOT NULL THEN RAISE EXCEPTION 'Another customer could read payment instructions';END IF;
  BEGIN
   PERFORM public.kkmp_web_order_status_v1(order_id,'processing');
   RAISE EXCEPTION 'A customer could update order status';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',manager)::text,true);
  PERFORM public.kkmp_web_order_status_v1(order_id,'processing');
  PERFORM public.kkmp_web_order_status_v1(order_id,'ready_to_ship');
  PERFORM public.kkmp_web_order_status_v1(order_id,'shipped');
  PERFORM public.kkmp_web_order_status_v1(order_id,'delivered');
  PERFORM public.kkmp_web_order_status_v1(order_id,'completed');
  IF (SELECT payment_status FROM public.orders WHERE id=order_id)<>'paid' THEN RAISE EXCEPTION 'COD fulfillment did not set payment to paid';END IF;
  IF NOT EXISTS(SELECT 1 FROM kkmp_finance.postings WHERE source_id=order_id AND event_type='completion' AND credit='sales') THEN
   RAISE EXCEPTION 'A web order did not reach the shared ledger';
  END IF;
  PERFORM public.kkmp_web_delivery_zone_v1(shop,NULL,'Fixture area','Surakarta','Laweyan',4500,true);

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',shopper)::text,true);
  INSERT INTO public.addresses(user_id,recipient_name,phone,city,province,district,address_line) VALUES
   (shopper,'Fixture recipient','080000000000','Surakarta','Jawa Tengah','Laweyan','Fixture address') RETURNING id INTO address_id;
  INSERT INTO public.addresses(user_id,recipient_name,phone,city,province,district,address_line) VALUES
   (shopper,'Fixture outside','080000000000','Outside city','Jawa Tengah','Outside district','Fixture address') RETURNING id INTO other_address;
  PERFORM public.add_to_cart(product,NULL,1);
  BEGIN
   PERFORM public.kkmp_web_quote_checkout_v1(other_address,'local_delivery');
   RAISE EXCEPTION USING ERRCODE='Z0002',MESSAGE='An unserved address was quoted';
  EXCEPTION WHEN raise_exception THEN
   IF SQLERRM<>'Delivery outside service area' THEN RAISE;END IF;
  END;
  review:=public.kkmp_web_quote_checkout_v1(address_id,'local_delivery');
  IF (review->>'shipping')::numeric<>4500 OR (review->>'total')::numeric<>19500 THEN RAISE EXCEPTION 'Incorrect local delivery quote';END IF;
  BEGIN
   PERFORM public.kkmp_web_place_order_v1(gen_random_uuid(),review->>'review_key',address_id,'local_delivery','manual_transfer');
   RAISE EXCEPTION USING ERRCODE='Z0002',MESSAGE='Checkout accepted transfer without a configured bank';
  EXCEPTION WHEN raise_exception THEN
   IF SQLERRM<>'Bank transfer unavailable' THEN RAISE;END IF;
  END;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',manager)::text,true);
  PERFORM public.kkmp_web_store_payment_v1(shop,'Fixture bank','Fixture account','000000001');
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',shopper)::text,true);
  review:=public.kkmp_web_quote_checkout_v1(address_id,'local_delivery');
  pending_transfer:=public.kkmp_web_place_order_v1(gen_random_uuid(),review->>'review_key',address_id,'local_delivery','manual_transfer');
  IF (SELECT reserved_qty FROM public.inventory WHERE id=inv)<>1 THEN RAISE EXCEPTION 'Transfer checkout did not reserve stock';END IF;
  file_path:=shopper||'/'||pending_transfer||'/'||repeat('a',64)||'.jpg';
  INSERT INTO storage.objects(bucket_id,name,owner) VALUES('payment-proofs',file_path,shopper);
  proof:=public.kkmp_web_submit_payment_proof_v1(pending_transfer,file_path,'Fixture bank','Fixture shopper');
  IF public.kkmp_web_submit_payment_proof_v1(pending_transfer,file_path,'Fixture bank','Fixture shopper') IS DISTINCT FROM proof THEN
   RAISE EXCEPTION 'Retry duplicated proof submission';
  END IF;

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',manager)::text,true);
  PERFORM public.kkmp_web_store_payment_v1(shop,'Changed fixture bank','Fixture account','000000002');
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',stranger)::text,true);
  IF public.kkmp_web_payment_instructions_v1(pending_transfer) IS NOT NULL THEN RAISE EXCEPTION 'Another customer could read a transfer account';END IF;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',shopper)::text,true);
  IF public.kkmp_web_payment_instructions_v1(pending_transfer)->>'account_number' IS DISTINCT FROM '000000001' THEN
   RAISE EXCEPTION 'Changing bank details changed an existing order instruction';
  END IF;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',manager)::text,true);
  PERFORM public.kkmp_web_verify_payment_v1(proof,true,'Fixture proof confirmed');
  IF (SELECT payment_status FROM public.orders WHERE id=pending_transfer)<>'paid' THEN RAISE EXCEPTION 'Web transfer could not be verified by admin';END IF;

  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',shopper)::text,true);
  SELECT available_qty INTO initial_count FROM public.inventory WHERE id=inv;
  PERFORM public.add_to_cart(product,NULL,1);
  review:=public.kkmp_web_quote_checkout_v1(NULL,'pickup');
  order_id:=public.kkmp_web_place_order_v1(gen_random_uuid(),review->>'review_key',NULL,'pickup','cod',NULL,'Fixture contact','080000000000',NULL);
  PERFORM public.cancel_my_order(order_id,'Fixture cancellation');
  SELECT available_qty INTO after_count FROM public.inventory WHERE id=inv;
  IF initial_count<>after_count THEN RAISE EXCEPTION 'Cancelled checkout did not restore the right quantity';END IF;

  RAISE EXCEPTION USING ERRCODE='Z0001',MESSAGE='Rollback verified fixtures';
 EXCEPTION WHEN SQLSTATE 'Z0001' THEN
  RAISE NOTICE 'Storefront catalog, cart, review, COD, delivery, transfer, proof, access and cancellation passed.';
 END;
END;
$storefront_test$;
