CREATE OR REPLACE FUNCTION public.reset_account_transactions(_user_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE r record; cross_owner boolean; table_name text;
reset_tables text[] := ARRAY['sale_items','sales_order_items','sales_return_items','sales_payments','sales_returns','quotation_items','quotations','sales_orders','sales','inventory_purchase_items','inventory_purchases','stock_movements','stock_transfers','finance_payments','finance_transfers','expenses','finance_audit_logs','customer_interactions','marketing_activities','marketing_reach','campaign_results','campaign_share_plan','tax_expenses','tax_purchases','tax_sales','tax_imports','vat_returns','income_tax_records','paye_records','withholding_records'];
BEGIN
PERFORM pg_advisory_xact_lock(hashtextextended(_user_id::text,0));
IF NOT public.has_role(_user_id,'admin') OR EXISTS(SELECT 1 FROM public.deactivated_accounts WHERE user_id=_user_id) THEN RAISE EXCEPTION 'Only an active business administrator can reset the account'; END IF;
FOR r IN SELECT c.relname child_table,p.relname parent_table,ca.attname child_column,pa.attname parent_column FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid JOIN pg_class p ON p.oid=k.confrelid JOIN pg_attribute ca ON ca.attrelid=c.oid AND ca.attnum=k.conkey[1] JOIN pg_attribute pa ON pa.attrelid=p.oid AND pa.attnum=k.confkey[1] WHERE k.contype='f' AND cardinality(k.conkey)=1 AND p.relnamespace='public'::regnamespace AND (p.relname=ANY(reset_tables) OR p.relname='tax_documents') AND EXISTS(SELECT 1 FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attname='user_id') LOOP
EXECUTE format('SELECT EXISTS(SELECT 1 FROM public.%I c JOIN public.%I p ON c.%I=p.%I WHERE p.user_id=$1 AND c.user_id IS DISTINCT FROM $1)',r.child_table,r.parent_table,r.child_column,r.parent_column) INTO cross_owner USING _user_id;
IF cross_owner THEN RAISE EXCEPTION 'Reset blocked by a record linked across business owners'; END IF;
END LOOP;
DELETE FROM public.tax_documents WHERE user_id=_user_id AND sale_id IS NOT NULL;
FOREACH table_name IN ARRAY reset_tables LOOP EXECUTE format('DELETE FROM public.%I WHERE user_id=$1',table_name) USING _user_id; END LOOP;
DELETE FROM public.admin_audit_logs WHERE actor_id=_user_id;
UPDATE public.products SET stock_quantity=0,updated_at=now() WHERE user_id=_user_id;
UPDATE public.customers SET converted_sale_id=NULL,first_purchase_at=NULL,last_activity_at=NULL,last_contacted_at=NULL,next_follow_up=NULL,converted_at=NULL WHERE user_id=_user_id;
END $$;
REVOKE ALL ON FUNCTION public.reset_account_transactions(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.reset_account_transactions(uuid) TO service_role;