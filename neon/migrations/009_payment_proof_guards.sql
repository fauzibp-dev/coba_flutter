-- QA only. Coordinate with Android/gateway before release.
-- statement
CREATE UNIQUE INDEX kkmp_proof_path_once ON public.manual_payment_proofs(order_id,proof_path);

-- statement
REVOKE INSERT ON public.manual_payment_proofs FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE OR REPLACE FUNCTION public.submit_manual_payment_proof(p_order_id uuid,p_proof_path text,p_bank_name text DEFAULT NULL,p_payer_name text DEFAULT NULL,p_amount numeric DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE o public.orders%rowtype;pay public.payments%rowtype;existing public.manual_payment_proofs%rowtype;rid uuid;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order_id AND user_id=auth.uid() FOR UPDATE;
 IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='42501';END IF;
 IF p_proof_path IS NULL OR NOT coalesce(public.kkmp_media_allowed_v1('payment-proofs',p_proof_path,'upload'),false) OR p_proof_path !~* '^[0-9a-f-]{36}/[0-9a-f-]{36}/[a-z0-9_-]+\.(jpg|jpeg|png|webp|pdf)$' THEN RAISE EXCEPTION 'Invalid proof path';END IF;
 SELECT * INTO existing FROM public.manual_payment_proofs WHERE order_id=o.id AND proof_path=p_proof_path;
 IF existing.id IS NOT NULL THEN IF existing.amount IS DISTINCT FROM p_amount THEN RAISE EXCEPTION 'Conflicting proof retry';END IF;RETURN existing.id;END IF;
 IF o.payment_method<>'manual_transfer' OR o.payment_status<>'pending' OR o.status<>'pending_payment' OR (o.payment_due_at IS NOT NULL AND o.payment_due_at<now()) THEN RAISE EXCEPTION 'Payment proof not allowed';END IF;
 IF p_amount IS NULL OR p_amount<=0 OR p_amount>1000000000 OR p_amount<>round(p_amount,2) THEN RAISE EXCEPTION 'Invalid proof amount';END IF;
 IF EXISTS(SELECT 1 FROM public.manual_payment_proofs WHERE order_id=o.id AND status='pending') THEN RAISE EXCEPTION 'Existing proof awaits review';END IF;
 SELECT * INTO pay FROM public.payments WHERE order_id=o.id FOR UPDATE;
 IF pay.id IS NULL OR pay.method<>'manual_transfer' OR pay.status<>'pending' THEN RAISE EXCEPTION 'Payment record unavailable';END IF;
 INSERT INTO public.manual_payment_proofs(payment_id,order_id,user_id,proof_path,bank_name,payer_name,amount) VALUES(pay.id,o.id,auth.uid(),p_proof_path,left(nullif(trim(p_bank_name),''),120),left(nullif(trim(p_payer_name),''),120),p_amount) RETURNING id INTO rid;
 INSERT INTO public.notifications(user_id,type,title,body,data) VALUES(auth.uid(),'payment','Bukti pembayaran terkirim','Bukti transfer sedang diverifikasi.',jsonb_build_object('order_id',o.id));
 RETURN rid;END $$;

-- statement
CREATE OR REPLACE FUNCTION public.verify_manual_payment_proof(p_proof_id uuid,p_approved boolean,p_note text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v public.manual_payment_proofs%rowtype;o public.orders%rowtype;pay public.payments%rowtype;oid uuid;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL OR p_approved IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 SELECT order_id INTO oid FROM public.manual_payment_proofs WHERE id=p_proof_id;
 SELECT * INTO o FROM public.orders WHERE id=oid FOR UPDATE;
 IF o.id IS NULL OR NOT coalesce(public.is_store_staff(o.store_id),false) THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE='42501';END IF;
 SELECT * INTO v FROM public.manual_payment_proofs WHERE id=p_proof_id AND order_id=o.id FOR UPDATE;
 IF v.id IS NULL OR v.user_id IS DISTINCT FROM o.user_id OR v.status<>'pending' THEN RAISE EXCEPTION 'Proof not eligible for review';END IF;
 IF p_approved THEN
  SELECT * INTO pay FROM public.payments WHERE id=v.payment_id AND order_id=o.id FOR UPDATE;
  IF o.payment_method<>'manual_transfer' OR o.status<>'pending_payment' OR o.payment_status<>'pending' OR pay.id IS NULL OR pay.status<>'pending' OR pay.method<>'manual_transfer' OR v.amount IS DISTINCT FROM o.total_amount OR pay.amount IS DISTINCT FROM o.total_amount OR (o.payment_due_at IS NOT NULL AND v.created_at>o.payment_due_at) OR NOT coalesce(public.kkmp_media_allowed_v1('payment-proofs',v.proof_path,'read'),false) THEN RAISE EXCEPTION 'Payment amount, proof or order state requires reconciliation';END IF;
 END IF;
 UPDATE public.manual_payment_proofs SET status=CASE WHEN p_approved THEN 'approved' ELSE 'rejected' END,admin_note=left(p_note,500),verified_by=auth.uid(),verified_at=now(),updated_at=now() WHERE id=v.id;
 IF p_approved THEN
  UPDATE public.orders SET status='paid',payment_status='paid',updated_at=now() WHERE id=o.id;
  UPDATE public.payments SET status='paid',paid_at=now(),updated_at=now() WHERE id=pay.id;
  INSERT INTO public.order_status_history(order_id,status,note,actor_id) VALUES(o.id,'paid',coalesce(left(p_note,500),'Manual transfer verified'),auth.uid());
  INSERT INTO public.notifications(user_id,type,title,body,data) VALUES(o.user_id,'payment','Pembayaran terverifikasi','Pembayaran pesanan '||o.order_number||' sudah diterima.',jsonb_build_object('order_id',o.id));
 ELSE
  INSERT INTO public.notifications(user_id,type,title,body,data) VALUES(o.user_id,'payment','Bukti pembayaran ditolak',coalesce(left(p_note,500),'Silakan unggah ulang bukti pembayaran yang valid.'),jsonb_build_object('order_id',o.id));
 END IF;
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(o.store_id,auth.uid(),'payment_proof_reviewed','payment_proof',v.id::text,jsonb_build_object('approved',p_approved));
END $$;

-- statement
CREATE OR REPLACE FUNCTION public.admin_update_order_status(p_order_id uuid, p_status text, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_order public.orders%rowtype; r record; v_allowed boolean:=false;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if v_order.id is null or not public.is_store_staff(v_order.store_id) then raise exception 'Not authorized'; end if;

  v_allowed := case v_order.status
    when 'pending_payment' then p_status in ('paid','cancelled')
    when 'paid' then p_status in ('confirmed','refund_pending')
    when 'confirmed' then p_status in ('processing','cancelled','refund_pending')
    when 'processing' then p_status in ('ready_to_ship','cancelled','refund_pending')
    when 'ready_to_ship' then p_status in ('shipped','cancelled','refund_pending')
    when 'shipped' then p_status in ('delivered','refund_pending')
    when 'delivered' then p_status in ('completed','refund_pending')
    when 'completed' then p_status in ('refund_pending')
    when 'refund_pending' then p_status in ('refunded')
    else false
  end;
  if not v_allowed then raise exception 'Invalid order transition from % to %',v_order.status,p_status; end if;
  if p_status='paid' and v_order.payment_method='manual_transfer' then raise exception 'Use verified payment proof';end if;
  if p_status='refunded' and not exists(select 1 from public.refunds where order_id=p_order_id and status='completed') then raise exception 'Completed refund record required';end if;

  if p_status='cancelled' and v_order.payment_status='paid' then
    raise exception 'Paid order must enter refund_pending instead of cancelled';
  end if;

  if p_status='confirmed' and v_order.status='paid' then
    update public.inventory i
      set reserved_qty=greatest(0,i.reserved_qty-oi.quantity)
      from public.order_items oi
      where oi.order_id=p_order_id
        and i.product_id=oi.product_id
        and ((oi.variant_id is null and i.variant_id is null) or i.variant_id=oi.variant_id);
    insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id)
      select v_order.store_id,product_id,variant_id,'sale',-quantity,'Order confirmed after payment',p_order_id,auth.uid()
      from public.order_items where order_id=p_order_id;
  end if;

  if p_status='cancelled' then
    for r in select * from public.order_items where order_id=p_order_id loop
      if v_order.status='pending_payment' then
        update public.inventory set available_qty=available_qty+r.quantity,reserved_qty=greatest(0,reserved_qty-r.quantity)
          where product_id=r.product_id and ((r.variant_id is null and variant_id is null) or variant_id=r.variant_id);
      else
        update public.inventory set available_qty=available_qty+r.quantity
          where product_id=r.product_id and ((r.variant_id is null and variant_id is null) or variant_id=r.variant_id);
      end if;
      insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id)
      values(v_order.store_id,r.product_id,r.variant_id,'cancellation',r.quantity,coalesce(p_note,'Admin cancellation'),p_order_id,auth.uid());
    end loop;
  end if;

  update public.orders
    set status=p_status,
        payment_status=case
          when p_status='paid' then 'paid'
          when p_status='refunded' then 'refunded'
          when p_status='cancelled' then 'cancelled'
          when p_status='completed' and payment_method='cod' then 'paid'
          else payment_status
        end
    where id=p_order_id;

  if p_status='paid' then
    update public.payments set status='paid',paid_at=now() where order_id=p_order_id;
  elsif p_status='refunded' then
    update public.payments set status='refunded' where order_id=p_order_id;
  elsif p_status='cancelled' then
    update public.payments set status='cancelled' where order_id=p_order_id;
  elsif p_status='completed' and v_order.payment_method='cod' then
    update public.payments set status='paid',paid_at=coalesce(paid_at,now()) where order_id=p_order_id;
  end if;

  insert into public.order_status_history(order_id,status,note,actor_id)
    values(p_order_id,p_status,p_note,auth.uid());
  insert into public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value)
    values(v_order.store_id,auth.uid(),'order_status_changed','order',p_order_id::text,jsonb_build_object('from',v_order.status,'to',p_status,'note',p_note));
end;
$function$;

-- statement
REVOKE ALL ON FUNCTION public.submit_manual_payment_proof(uuid,text,text,text,numeric) FROM PUBLIC,anon;

-- statement
REVOKE ALL ON FUNCTION public.verify_manual_payment_proof(uuid,boolean,text) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.submit_manual_payment_proof(uuid,text,text,text,numeric) TO authenticated,kkmp_authenticated_permissions;

-- statement
GRANT EXECUTE ON FUNCTION public.verify_manual_payment_proof(uuid,boolean,text) TO authenticated,kkmp_authenticated_permissions;
