-- Provisional ledger policy, QA only; no historical online backfill.
-- statement
CREATE SCHEMA kkmp_finance;

-- statement
REVOKE ALL ON SCHEMA kkmp_finance FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE TABLE kkmp_finance.postings(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,store_id uuid NOT NULL,origin text NOT NULL CHECK(origin IN ('pos','marketplace','procurement')),source_id uuid NOT NULL,event_type text NOT NULL,line_key text NOT NULL,posted_at timestamptz NOT NULL,debit text NOT NULL,credit text NOT NULL,amount numeric(18,2) NOT NULL CHECK(amount>0),created_at timestamptz NOT NULL DEFAULT now(),CHECK(debit<>credit),UNIQUE(origin,source_id,event_type,line_key));

-- statement
CREATE INDEX kkmp_finance_store_period ON kkmp_finance.postings(store_id,posted_at,id);

-- statement
CREATE TABLE kkmp_finance.online_orders(order_id uuid PRIMARY KEY,store_id uuid NOT NULL,opened_at timestamptz NOT NULL,recognized_at timestamptz,paid_at timestamptz,paid_amount numeric(18,2),payment_id uuid);

-- statement
CREATE TABLE kkmp_finance.item_cost_snapshots(item_id uuid PRIMARY KEY,order_id uuid NOT NULL,quantity integer NOT NULL CHECK(quantity>0),unit_cost numeric(18,2) CHECK(unit_cost>=0),captured_at timestamptz NOT NULL DEFAULT now());

-- statement
CREATE INDEX kkmp_finance_snapshots_order ON kkmp_finance.item_cost_snapshots(order_id);

-- statement
CREATE TABLE kkmp_finance.issues(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,store_id uuid NOT NULL,origin text NOT NULL,source_id uuid NOT NULL,code text NOT NULL,detail text NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),UNIQUE(origin,source_id,code));

-- statement
ALTER TABLE kkmp_finance.postings ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_finance.online_orders ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_finance.item_cost_snapshots ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_finance.issues ENABLE ROW LEVEL SECURITY;

-- statement
REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_finance FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE FUNCTION kkmp_finance.issue(s uuid,o text,x uuid,c text,d text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ INSERT INTO kkmp_finance.issues(store_id,origin,source_id,code,detail) VALUES(s,o,x,c,d) ON CONFLICT(origin,source_id,code) DO NOTHING $$;

-- statement
CREATE FUNCTION kkmp_finance.post_pair(s uuid,o text,x uuid,e text,l text,at timestamptz,d text,c text,a numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF a=0 THEN RETURN;END IF;IF a IS NULL OR a<0 OR a<>round(a,2) OR a>9999999999999999.99 THEN RAISE EXCEPTION 'Invalid posting amount';END IF;INSERT INTO kkmp_finance.postings(store_id,origin,source_id,event_type,line_key,posted_at,debit,credit,amount) VALUES(s,o,x,e,l,at,d,c,a) ON CONFLICT(origin,source_id,event_type,line_key) DO NOTHING;IF NOT EXISTS(SELECT 1 FROM kkmp_finance.postings WHERE origin=o AND source_id=x AND event_type=e AND line_key=l AND store_id=s AND debit=d AND credit=c AND amount=a) THEN RAISE EXCEPTION 'Conflicting posting replay';END IF;END $$;

-- statement
CREATE FUNCTION kkmp_finance.mirror_pos() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_finance.post_pair(NEW.store_id,'pos',NEW.source_id,NEW.source_type,NEW.id::text,NEW.posted_at,NEW.debit,NEW.credit,NEW.amount);RETURN NEW;END $$;

-- statement
INSERT INTO kkmp_finance.postings(store_id,origin,source_id,event_type,line_key,posted_at,debit,credit,amount) SELECT store_id,'pos',source_id,source_type,id::text,posted_at,debit,credit,amount FROM kkmp_pos.journal ON CONFLICT(origin,source_id,event_type,line_key) DO NOTHING;

-- statement
CREATE TRIGGER kkmp_finance_mirror_pos AFTER INSERT ON kkmp_pos.journal FOR EACH ROW EXECUTE FUNCTION kkmp_finance.mirror_pos();

-- statement
CREATE FUNCTION kkmp_finance.track_order() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN INSERT INTO kkmp_finance.online_orders(order_id,store_id,opened_at) VALUES(NEW.id,NEW.store_id,NEW.created_at) ON CONFLICT(order_id) DO NOTHING;RETURN NEW;END $$;

-- statement
CREATE TRIGGER kkmp_finance_track_order AFTER INSERT ON public.orders FOR EACH ROW EXECUTE FUNCTION kkmp_finance.track_order();

-- statement
CREATE FUNCTION kkmp_finance.snapshot_item() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE c numeric;BEGIN IF EXISTS(SELECT 1 FROM kkmp_finance.online_orders WHERE order_id=NEW.order_id) THEN SELECT unit_cost INTO c FROM kkmp_pos.product_costs WHERE product_id=NEW.product_id;INSERT INTO kkmp_finance.item_cost_snapshots(item_id,order_id,quantity,unit_cost) VALUES(NEW.id,NEW.order_id,NEW.quantity,c) ON CONFLICT(item_id) DO NOTHING;END IF;RETURN NEW;END $$;

-- statement
CREATE TRIGGER kkmp_finance_snapshot_item AFTER INSERT ON public.order_items FOR EACH ROW EXECUTE FUNCTION kkmp_finance.snapshot_item();

-- statement
CREATE FUNCTION kkmp_finance.payment_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE tr kkmp_finance.online_orders%rowtype;o public.orders%rowtype;credit_account text;
BEGIN
 IF NEW.status IS DISTINCT FROM 'paid' THEN RETURN NEW;END IF;
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.id IS NULL THEN RETURN NEW;END IF;
 SELECT * INTO tr FROM kkmp_finance.online_orders WHERE order_id=o.id FOR UPDATE;
 IF tr.order_id IS NULL THEN PERFORM kkmp_finance.issue(o.store_id,'marketplace',o.id,'legacy_payment_unposted','Payment relates to an order created before ledger cutover; reconcile manually.');RETURN NEW;END IF;
 IF tr.paid_at IS NOT NULL THEN IF tr.payment_id IS DISTINCT FROM NEW.id OR tr.paid_amount IS DISTINCT FROM NEW.amount THEN PERFORM kkmp_finance.issue(o.store_id,'marketplace',o.id,'payment_changed_after_posting','Payment changed after initial posting; correction required.');END IF;RETURN NEW;END IF;
 IF NEW.paid_at IS NULL OR NEW.amount IS NULL OR NEW.amount<>o.total_amount OR NEW.amount<0 OR NEW.amount<>round(NEW.amount,2) OR NEW.amount>9999999999999999.99 OR NEW.method IS DISTINCT FROM o.payment_method OR NEW.method NOT IN ('cod','manual_transfer') THEN PERFORM kkmp_finance.issue(o.store_id,'marketplace',o.id,'payment_mismatch','Recorded payment amount, method or timestamp requires review.');RETURN NEW;END IF;
 credit_account:=CASE WHEN tr.recognized_at IS NULL THEN 'customer_advance' ELSE 'accounts_receivable' END;
 PERFORM kkmp_finance.post_pair(o.store_id,'marketplace',NEW.id,'payment','receipt',NEW.paid_at,CASE WHEN NEW.method='cod' THEN 'cod_clearing' ELSE 'noncash_clearing' END,credit_account,NEW.amount);
 UPDATE kkmp_finance.online_orders SET paid_at=NEW.paid_at,paid_amount=NEW.amount,payment_id=NEW.id WHERE order_id=o.id;
 RETURN NEW;
END $$;

-- statement
CREATE TRIGGER kkmp_finance_payment_event AFTER INSERT OR UPDATE OF status,paid_at,amount,method ON public.payments FOR EACH ROW EXECUTE FUNCTION kkmp_finance.payment_event();

-- statement
CREATE FUNCTION kkmp_finance.completion_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE tr kkmp_finance.online_orders%rowtype;goods numeric;cost numeric;n integer;missing integer;debit_account text;
BEGIN
 IF NEW.status='refunded' AND NOT EXISTS(SELECT 1 FROM public.refunds WHERE order_id=NEW.id AND status='completed') THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'refund_without_record','Refunded order has no completed refund record.');END IF;
 IF NEW.status IS DISTINCT FROM 'completed' THEN RETURN NEW;END IF;
 SELECT * INTO tr FROM kkmp_finance.online_orders WHERE order_id=NEW.id FOR UPDATE;
 IF tr.order_id IS NULL THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'legacy_completion_unposted','Order created before ledger cutover; reconcile historical costs and revenue.');RETURN NEW;END IF;
 IF tr.recognized_at IS NOT NULL THEN RETURN NEW;END IF;
 goods:=NEW.subtotal-NEW.discount_amount;
 IF goods<0 OR goods+NEW.shipping_cost<>NEW.total_amount OR goods<>round(goods,2) OR NEW.shipping_cost<>round(NEW.shipping_cost,2) OR NEW.total_amount>9999999999999999.99 THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'order_totals_mismatch','Order totals or precision require review.');RETURN NEW;END IF;
 debit_account:=CASE WHEN tr.paid_amount=NEW.total_amount THEN 'customer_advance' ELSE 'accounts_receivable' END;
 PERFORM kkmp_finance.post_pair(NEW.store_id,'marketplace',NEW.id,'completion','goods',now(),debit_account,'sales',goods);
 PERFORM kkmp_finance.post_pair(NEW.store_id,'marketplace',NEW.id,'completion','shipping',now(),debit_account,'shipping_income',NEW.shipping_cost);
 SELECT count(*),count(*) FILTER(WHERE s.item_id IS NULL OR s.unit_cost IS NULL OR s.quantity<>i.quantity),sum(s.unit_cost*i.quantity) INTO n,missing,cost FROM public.order_items i LEFT JOIN kkmp_finance.item_cost_snapshots s ON s.item_id=i.id AND s.order_id=i.order_id WHERE i.order_id=NEW.id;
 IF n=0 OR missing>0 OR cost IS NULL OR cost>9999999999999999.99 THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'missing_historical_hpp','Do not publish margin until historical HPP is resolved.');ELSE PERFORM kkmp_finance.post_pair(NEW.store_id,'marketplace',NEW.id,'completion','cogs',now(),'cogs','inventory',cost);END IF;
 UPDATE kkmp_finance.online_orders SET recognized_at=now() WHERE order_id=NEW.id;RETURN NEW;
END $$;

-- statement
CREATE TRIGGER kkmp_finance_completion_event AFTER UPDATE OF status ON public.orders FOR EACH ROW WHEN(OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION kkmp_finance.completion_event();

-- statement
CREATE FUNCTION kkmp_finance.refund_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE s uuid;BEGIN IF NEW.status='completed' THEN SELECT store_id INTO s FROM public.orders WHERE id=NEW.order_id;IF s IS NOT NULL THEN PERFORM kkmp_finance.issue(s,'marketplace',NEW.id,'refund_review_required','Validate actual refund and returned quantities before posting reversal.');END IF;END IF;RETURN NEW;END $$;

-- statement
CREATE TRIGGER kkmp_finance_refund_event AFTER INSERT OR UPDATE OF status,amount,completed_at ON public.refunds FOR EACH ROW EXECUTE FUNCTION kkmp_finance.refund_event();

-- statement
CREATE OR REPLACE FUNCTION public.receive_purchase_order(p_purchase_order_id uuid, p_receipts jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  po public.purchase_orders%rowtype;
  x jsonb;
  item public.purchase_order_items%rowtype;
  v_qty integer;
  v_inv public.inventory%rowtype;
  v_all_received boolean;
  v_movement_id uuid;
begin
  select * into po from public.purchase_orders where id=p_purchase_order_id for update;
  if po.id is null or not public.is_store_staff(po.store_id) then raise exception 'Not authorized'; end if;
  if po.status not in ('ordered','partial','draft') then raise exception 'Purchase order cannot be received'; end if;
  if p_receipts is null or jsonb_array_length(p_receipts)=0 then raise exception 'No receipt quantities'; end if;

  for x in select * from jsonb_array_elements(p_receipts) loop
    select * into item
      from public.purchase_order_items
      where id=(x->>'item_id')::uuid and purchase_order_id=po.id
      for update;
    if item.id is null then raise exception 'Invalid purchase order item'; end if;

    v_qty:=(x->>'quantity')::integer;
    if v_qty<1 or item.received_quantity+v_qty>item.quantity then raise exception 'Invalid received quantity'; end if;

    select * into v_inv
      from public.inventory
      where product_id=item.product_id
        and ((item.variant_id is null and variant_id is null) or variant_id=item.variant_id)
      for update;
    if v_inv.id is null then
      insert into public.inventory(product_id,variant_id,available_qty,reserved_qty)
      values(item.product_id,item.variant_id,0,0)
      returning * into v_inv;
    end if;

    update public.inventory
      set available_qty=available_qty+v_qty,updated_at=now()
      where id=v_inv.id;
    update public.purchase_order_items
      set received_quantity=received_quantity+v_qty
      where id=item.id;

    insert into public.inventory_movements(
      store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id
    ) values(
      po.store_id,item.product_id,item.variant_id,'purchase',v_qty,
      'Purchase order receipt',po.id,auth.uid()
    ) RETURNING id INTO v_movement_id;
    IF item.unit_cost*v_qty=round(item.unit_cost*v_qty,2) AND item.unit_cost*v_qty<=9999999999999999.99 THEN
      PERFORM kkmp_finance.post_pair(po.store_id,'procurement',v_movement_id,'receipt','inventory',now(),'inventory','goods_received_not_invoiced',item.unit_cost*v_qty);
    ELSE
      PERFORM kkmp_finance.issue(po.store_id,'procurement',v_movement_id,'receipt_cost_invalid','Receipt cost precision or size requires review.');
    END IF;
  end loop;

  select not exists(
    select 1 from public.purchase_order_items
    where purchase_order_id=po.id and received_quantity<quantity
  ) into v_all_received;

  update public.purchase_orders
    set status=case when v_all_received then 'received' else 'partial' end,
        updated_at=now()
    where id=po.id;

  insert into public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value)
  values(po.store_id,auth.uid(),'purchase_order_received','purchase_order',po.id::text,
         jsonb_build_object('completed',v_all_received));
end;
$function$;

-- statement
CREATE FUNCTION public.kkmp_finance_journal_v1(p_store_id uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE lo timestamptz;hi timestamptz;BEGIN PERFORM kkmp_pos.require_manager(p_store_id);IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid report period';END IF;lo:=p_from::timestamp AT TIME ZONE 'Asia/Jakarta';hi:=(p_to+1)::timestamp AT TIME ZONE 'Asia/Jakarta';RETURN jsonb_build_object(
'count',(SELECT count(*) FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),
'debit_total',coalesce((SELECT sum(amount) FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),0),
'credit_total',coalesce((SELECT sum(amount) FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),0),
'accounts',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT account,sum(debit) debit,sum(credit) credit FROM(SELECT debit account,amount debit,0::numeric credit FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi UNION ALL SELECT credit account,0::numeric debit,amount credit FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi) x GROUP BY account ORDER BY account)t),'[]'::jsonb),
'journal',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,origin,source_id,event_type,posted_at,debit,credit,amount FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi ORDER BY posted_at DESC,id DESC LIMIT 500)t),'[]'::jsonb),
'issues',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,origin,source_id,code,detail,created_at FROM kkmp_finance.issues WHERE store_id=p_store_id ORDER BY created_at DESC,id DESC LIMIT 100)t),'[]'::jsonb),
'issue_count',(SELECT count(*) FROM kkmp_finance.issues WHERE store_id=p_store_id),
'legacy_orders',(SELECT count(*) FROM public.orders o WHERE o.store_id=p_store_id AND NOT EXISTS(SELECT 1 FROM kkmp_finance.online_orders tr WHERE tr.order_id=o.id))
);END $$;

-- statement
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_finance FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_finance_journal_v1(uuid,date,date) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_finance_journal_v1(uuid,date,date) TO authenticated,kkmp_authenticated_permissions;
