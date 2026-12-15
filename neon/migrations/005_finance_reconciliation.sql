-- statement
CREATE FUNCTION public.kkmp_finance_reconciliation_v1(p_store_id uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE lo timestamptz; hi timestamptz;
BEGIN
 PERFORM kkmp_pos.require_manager(p_store_id);
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid report period'; END IF;
 lo:=p_from::timestamp AT TIME ZONE 'Asia/Jakarta';hi:=(p_to+1)::timestamp AT TIME ZONE 'Asia/Jakarta';
 RETURN jsonb_build_object(
 'pos',public.kkmp_pos_report_v1(p_store_id,p_from,p_to)-'journal'-'closed_shifts',
 'online_payments',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT pay.method,count(*) AS payment_count,coalesce(sum(pay.amount),0) AS amount FROM public.payments pay JOIN public.orders o ON o.id=pay.order_id WHERE o.store_id=p_store_id AND pay.paid_at>=lo AND pay.paid_at<hi AND pay.status IN ('paid','refunded','partially_refunded') GROUP BY pay.method)t),'[]'::jsonb),
 'online_refunds',coalesce((SELECT sum(r.amount) FROM public.refunds r JOIN public.orders o ON o.id=r.order_id WHERE o.store_id=p_store_id AND r.status='completed' AND r.completed_at>=lo AND r.completed_at<hi),0),
 'online_orders',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT status,payment_status,count(*) AS order_count,sum(total_amount) AS amount FROM public.orders WHERE store_id=p_store_id AND created_at>=lo AND created_at<hi GROUP BY status,payment_status ORDER BY status,payment_status)t),'[]'::jsonb),
 'exceptions',jsonb_build_object(
 'paid_order_without_paid_timestamp',(SELECT count(*) FROM public.orders o WHERE o.store_id=p_store_id AND o.payment_status IN ('paid','refunded','partially_refunded') AND NOT EXISTS(SELECT 1 FROM public.payments pay WHERE pay.order_id=o.id AND pay.paid_at IS NOT NULL)),
 'refunded_order_without_completed_refund',(SELECT count(*) FROM public.orders o WHERE o.store_id=p_store_id AND o.payment_status IN ('refunded','partially_refunded') AND NOT EXISTS(SELECT 1 FROM public.refunds r WHERE r.order_id=o.id AND r.status='completed')),
 'multiple_paid_payment_records',(SELECT count(*) FROM (SELECT pay.order_id FROM public.payments pay JOIN public.orders o ON o.id=pay.order_id WHERE o.store_id=p_store_id AND pay.paid_at IS NOT NULL GROUP BY pay.order_id HAVING count(*)>1)t),
 'online_items_without_historical_hpp',(SELECT count(*) FROM public.order_items i JOIN public.orders o ON o.id=i.order_id WHERE o.store_id=p_store_id AND o.created_at>=lo AND o.created_at<hi)
 ));
END $$;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_finance_reconciliation_v1(uuid,date,date) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_finance_reconciliation_v1(uuid,date,date) TO authenticated, kkmp_authenticated_permissions;
