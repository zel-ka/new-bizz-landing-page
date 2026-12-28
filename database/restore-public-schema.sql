SET check_function_bodies = false;
--
-- PostgreSQL database dump
--


-- Dumped from database version 17.11
-- Dumped by pg_dump version 18.7 (Debian 18.7-1)


--
-- Name: app_role; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.app_role AS ENUM (
    'admin',
    'manager',
    'cashier',
    'staff'
);


--
-- Name: handle_new_user(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_new_user() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, phone, business_name, business_type, legal_form, sector, region, size_category, employee_count, annual_turnover, does_import, does_export, tax_registrations, activities)
  VALUES (
    NEW.id,
    NEW.raw_user_meta_data->>'full_name',
    COALESCE(NEW.phone, NEW.raw_user_meta_data->>'phone'),
    NEW.raw_user_meta_data->>'business_name',
    NEW.raw_user_meta_data->>'business_type',
    NEW.raw_user_meta_data->>'legal_form',
    NEW.raw_user_meta_data->>'sector',
    NEW.raw_user_meta_data->>'region',
    COALESCE(NEW.raw_user_meta_data->>'size_category', 'Not set'),
    CASE WHEN NEW.raw_user_meta_data->>'employee_count' ~ '^[0-9]{1,9}$' THEN (NEW.raw_user_meta_data->>'employee_count')::integer ELSE NULL END,
    CASE WHEN NEW.raw_user_meta_data->>'annual_turnover' ~ '^[0-9]+([.][0-9]+)?$' THEN (NEW.raw_user_meta_data->>'annual_turnover')::numeric ELSE NULL END,
    COALESCE(NEW.raw_user_meta_data->>'does_import' = 'true', false),
    COALESCE(NEW.raw_user_meta_data->>'does_export' = 'true', false),
    COALESCE(ARRAY(SELECT jsonb_array_elements_text(CASE WHEN jsonb_typeof(NEW.raw_user_meta_data->'tax_registrations') = 'array' THEN NEW.raw_user_meta_data->'tax_registrations' ELSE '[]'::jsonb END)), '{}'),
    '{}'
  )
  ON CONFLICT (id) DO NOTHING;
  INSERT INTO public.user_roles (user_id, role) VALUES (NEW.id, 'staff') ON CONFLICT (user_id, role) DO NOTHING;
  RETURN NEW;
END; $$;


--
-- Name: has_capability(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_capability(_business_id uuid, _capability text) RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  c public.business_characteristics;
  s public.business_subscription;
  eligible boolean := true;
  entitled boolean := true;
begin
  select * into c from public.business_characteristics where business_id = _business_id;
  if c.business_id is null then return true; end if;
  eligible := case _capability
    when 'inventory' then coalesce((c.flags->>'uses_inventory')::boolean, true)
    when 'products' then coalesce((c.flags->>'sells_products')::boolean, true)
    when 'pos' then coalesce((c.flags->>'uses_pos')::boolean, true)
    when 'credit_sales' then coalesce((c.flags->>'accepts_credit')::boolean, true)
    when 'purchasing' then coalesce((c.flags->>'has_suppliers')::boolean, true)
    when 'suppliers' then coalesce((c.flags->>'has_suppliers')::boolean, true)
    when 'customers' then coalesce((c.flags->>'has_customers')::boolean, true)
    when 'employees' then coalesce((c.flags->>'has_employees')::boolean, coalesce(c.employee_count, 0) > 0)
    when 'payroll' then coalesce((c.flags->>'runs_payroll')::boolean, true) and coalesce((c.flags->>'has_employees')::boolean, coalesce(c.employee_count, 0) > 0)
    when 'multi_warehouse' then coalesce((c.flags->>'multi_location')::boolean, false)
    when 'stock_transfers' then coalesce((c.flags->>'multi_location')::boolean, false)
    when 'tax_vat' then 'VAT' = any (c.tax_registrations)
    when 'tax_import_export' then c.does_import or c.does_export
    else true
  end;
  select * into s from public.business_subscription where business_id = _business_id;
  if s.business_id is not null then
    entitled := s.status in ('active', 'trialing')
      and (s.expires_at is null or s.expires_at > now())
      and (
        s.plan = 'full'
        or (s.plan = 'standard' and _capability not in ('advanced_analytics', 'multi_warehouse', 'stock_transfers'))
        or (s.plan = 'starter' and _capability in ('sales','pos','products','inventory','customers','finance','expenses','tax','compliance','reports','administration'))
      );
  end if;
  return eligible and entitled;
end; $$;


--
-- Name: has_permission(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_permission(_user_id uuid, _permission_key text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT (
    EXISTS (SELECT 1 FROM public.user_roles ur JOIN public.role_permissions rp ON rp.role = ur.role WHERE ur.user_id = _user_id AND rp.permission_key = _permission_key)
    OR EXISTS (SELECT 1 FROM public.user_permission_overrides upo WHERE upo.user_id = _user_id AND upo.permission_key = _permission_key AND upo.effect = 'allow')
  ) AND NOT EXISTS (
    SELECT 1 FROM public.user_permission_overrides d WHERE d.user_id = _user_id AND d.permission_key = _permission_key AND d.effect = 'deny'
  );
$$;


--
-- Name: has_role(uuid, public.app_role); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_role(_user_id uuid, _role public.app_role) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _user_id AND role = _role)
$$;


--
-- Name: owner_alert_metrics(date, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.owner_alert_metrics(_day date, _low integer, _out integer) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$ SELECT jsonb_build_object('low_stock', (SELECT count(*) FROM public.products WHERE user_id=(select auth.uid()) AND active AND stock_quantity > coalesce(out_of_stock_threshold,_out) AND stock_quantity <= coalesce(low_stock_threshold,_low)), 'out_of_stock', (SELECT count(*) FROM public.products WHERE user_id=(select auth.uid()) AND active AND stock_quantity <= coalesce(out_of_stock_threshold,_out)), 'sales_count', (SELECT count(*) FROM public.sales WHERE user_id=(select auth.uid()) AND sale_date=_day AND lower(status)='completed'), 'sales_total', (SELECT coalesce(sum(total),0) FROM public.sales WHERE user_id=(select auth.uid()) AND sale_date=_day AND lower(status)='completed'), 'cash_received', (SELECT coalesce(sum(amount_paid),0) FROM public.sales WHERE user_id=(select auth.uid()) AND sale_date=_day AND lower(status)='completed')); $$;


--
-- Name: update_updated_at_column(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_updated_at_column() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$ BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;




--
-- Name: admin_audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.admin_audit_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    actor_id uuid DEFAULT auth.uid() NOT NULL,
    actor_label text,
    action text NOT NULL,
    resource_type text NOT NULL,
    resource_id text,
    previous_value text,
    new_value text,
    status text DEFAULT 'success'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.admin_audit_logs TO authenticated;
GRANT ALL ON public.admin_audit_logs TO service_role;


--
-- Name: business_characteristics; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.business_characteristics (
    business_id uuid NOT NULL,
    legal_form text,
    business_type text,
    sector text,
    employee_count integer,
    tax_registrations text[] DEFAULT '{}'::text[] NOT NULL,
    does_import boolean DEFAULT false NOT NULL,
    does_export boolean DEFAULT false NOT NULL,
    flags jsonb DEFAULT '{}'::jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.business_characteristics TO authenticated;
GRANT ALL ON public.business_characteristics TO service_role;


--
-- Name: business_locations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.business_locations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    name text NOT NULL,
    address text DEFAULT ''::text NOT NULL,
    phone text DEFAULT ''::text NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.business_locations TO authenticated;
GRANT ALL ON public.business_locations TO service_role;


--
-- Name: business_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.business_settings (
    setting_key text NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    setting_value text DEFAULT ''::text NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.business_settings TO authenticated;
GRANT ALL ON public.business_settings TO service_role;


--
-- Name: business_subscription; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.business_subscription (
    business_id uuid NOT NULL,
    plan text DEFAULT 'full'::text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    expires_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT ON public.business_subscription TO authenticated;
GRANT ALL ON public.business_subscription TO service_role;


--
-- Name: campaign_results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.campaign_results (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    campaign_id uuid NOT NULL,
    impressions integer DEFAULT 0 NOT NULL,
    reach integer DEFAULT 0 NOT NULL,
    engagement integer DEFAULT 0 NOT NULL,
    clicks integer DEFAULT 0 NOT NULL,
    leads integer DEFAULT 0 NOT NULL,
    customers_acquired integer DEFAULT 0 NOT NULL,
    revenue numeric DEFAULT 0 NOT NULL,
    extra_cost numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.campaign_results TO authenticated;
GRANT ALL ON public.campaign_results TO service_role;


--
-- Name: campaign_share_plan; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.campaign_share_plan (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    campaign_id uuid,
    channel_id uuid,
    channel text,
    content text NOT NULL,
    audience_id uuid,
    publish_date date,
    publish_time time without time zone,
    owner text,
    status text DEFAULT 'planned'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT campaign_share_plan_status_check CHECK ((status = ANY (ARRAY['planned'::text, 'scheduled'::text, 'published'::text, 'cancelled'::text])))
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.campaign_share_plan TO authenticated;
GRANT ALL ON public.campaign_share_plan TO service_role;


--
-- Name: capital_assets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.capital_assets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    category text,
    purchase_date date DEFAULT CURRENT_DATE NOT NULL,
    purchase_value numeric DEFAULT 0 NOT NULL,
    current_value numeric DEFAULT 0 NOT NULL,
    depreciation numeric DEFAULT 0 NOT NULL,
    useful_life integer DEFAULT 5 NOT NULL,
    status text DEFAULT 'Active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.capital_assets TO authenticated;
GRANT ALL ON public.capital_assets TO service_role;


--
-- Name: compliance_evidence; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.compliance_evidence (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    obligation_id uuid NOT NULL,
    document_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.compliance_evidence TO authenticated;
GRANT ALL ON public.compliance_evidence TO service_role;


--
-- Name: compliance_licences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.compliance_licences (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    obligation_id uuid,
    name text NOT NULL,
    licence_type text,
    authority text,
    reference text,
    issue_date date,
    expiry_date date,
    renewal_required boolean DEFAULT false NOT NULL,
    renewal_frequency text,
    fee_amount numeric,
    payment_status text,
    status text DEFAULT 'Active'::text NOT NULL,
    document_id uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.compliance_licences TO authenticated;
GRANT ALL ON public.compliance_licences TO service_role;


--
-- Name: compliance_obligations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.compliance_obligations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    rule_id uuid,
    name text NOT NULL,
    category text NOT NULL,
    authority text,
    description text,
    applicability text DEFAULT 'requires_review'::text NOT NULL,
    registration_state text,
    frequency text,
    period text,
    due_date date,
    expiry_date date,
    filing_required boolean DEFAULT false NOT NULL,
    filing_status text,
    payment_required boolean DEFAULT false NOT NULL,
    amount_due numeric,
    payment_status text,
    evidence_required boolean DEFAULT false NOT NULL,
    document_id uuid,
    reminder_on boolean DEFAULT true NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.compliance_obligations TO authenticated;
GRANT ALL ON public.compliance_obligations TO service_role;


--
-- Name: compliance_rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.compliance_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    category text NOT NULL,
    authority text,
    description text,
    basis text DEFAULT 'profile'::text NOT NULL,
    conditions jsonb DEFAULT '[]'::jsonb NOT NULL,
    frequency text DEFAULT 'Periodic'::text NOT NULL,
    requires_filing boolean DEFAULT false NOT NULL,
    requires_payment boolean DEFAULT false NOT NULL,
    requires_renewal boolean DEFAULT false NOT NULL,
    requires_evidence boolean DEFAULT false NOT NULL,
    due_rule jsonb,
    configured boolean DEFAULT false NOT NULL,
    notes text,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.compliance_rules TO authenticated;
GRANT ALL ON public.compliance_rules TO service_role;


--
-- Name: customer_channels; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.customer_channels (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    type text DEFAULT 'digital'::text NOT NULL,
    notes text,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_channels TO authenticated;
GRANT ALL ON public.customer_channels TO service_role;


--
-- Name: customer_interactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.customer_interactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    customer_id uuid NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    interaction_type text DEFAULT 'call'::text NOT NULL,
    channel text,
    outcome text,
    notes text,
    next_follow_up date,
    staff_name text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_interactions TO authenticated;
GRANT ALL ON public.customer_interactions TO service_role;


--
-- Name: customers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.customers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    phone text,
    location text,
    address text,
    customer_type text DEFAULT 'retail'::text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    channel_id uuid,
    segment text,
    source text,
    audience_id uuid,
    acquired_campaign_id uuid,
    first_interaction_at timestamp with time zone,
    first_purchase_at timestamp with time zone,
    last_activity_at timestamp with time zone,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    lifecycle_stage text DEFAULT 'active'::text NOT NULL,
    assigned_to uuid,
    assigned_to_name text,
    tags text[] DEFAULT '{}'::text[] NOT NULL,
    last_contacted_at timestamp with time zone,
    next_follow_up date,
    converted_at timestamp with time zone,
    converted_sale_id uuid
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customers TO authenticated;
GRANT ALL ON public.customers TO service_role;


--
-- Name: employees; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.employees (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    role text,
    department text,
    phone text,
    salary numeric DEFAULT 0 NOT NULL,
    status text DEFAULT 'Active'::text NOT NULL,
    hired_on date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.employees TO authenticated;
GRANT ALL ON public.employees TO service_role;


--
-- Name: expense_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.expense_categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    name text NOT NULL,
    parent_name text,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.expense_categories TO authenticated;
GRANT ALL ON public.expense_categories TO service_role;


--
-- Name: expenses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.expenses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    description text NOT NULL,
    category text,
    amount numeric DEFAULT 0 NOT NULL,
    expense_date date DEFAULT CURRENT_DATE NOT NULL,
    payment_method text,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.expenses TO authenticated;
GRANT ALL ON public.expenses TO service_role;


--
-- Name: finance_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.finance_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    account_type text DEFAULT 'Bank'::text NOT NULL,
    payment_method text DEFAULT 'Bank'::text NOT NULL,
    account_number text,
    currency text DEFAULT 'TZS'::text NOT NULL,
    opening_balance numeric DEFAULT 0 NOT NULL,
    status text DEFAULT 'Active'::text NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.finance_accounts TO authenticated;
GRANT ALL ON public.finance_accounts TO service_role;


--
-- Name: finance_audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.finance_audit_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    entity text NOT NULL,
    entity_id uuid,
    action text NOT NULL,
    description text,
    amount numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.finance_audit_logs TO authenticated;
GRANT ALL ON public.finance_audit_logs TO service_role;


--
-- Name: finance_payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.finance_payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    payment_type text DEFAULT 'Manual Payment'::text NOT NULL,
    payment_method text DEFAULT 'Cash'::text NOT NULL,
    account_id uuid,
    direction text DEFAULT 'out'::text NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    payment_date date DEFAULT CURRENT_DATE NOT NULL,
    reference text,
    customer_id uuid,
    customer_name text,
    supplier_id uuid,
    supplier_name text,
    invoice_number text,
    attachment_path text,
    description text,
    notes text,
    status text DEFAULT 'Completed'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.finance_payments TO authenticated;
GRANT ALL ON public.finance_payments TO service_role;


--
-- Name: finance_transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.finance_transfers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    from_account_id uuid,
    from_account_name text DEFAULT ''::text NOT NULL,
    to_account_id uuid,
    to_account_name text DEFAULT ''::text NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    transfer_date date DEFAULT CURRENT_DATE NOT NULL,
    reference text,
    description text,
    notes text,
    status text DEFAULT 'Completed'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.finance_transfers TO authenticated;
GRANT ALL ON public.finance_transfers TO service_role;


--
-- Name: income_tax_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.income_tax_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    period text NOT NULL,
    installment text,
    profit_base numeric DEFAULT 0 NOT NULL,
    tax_rate numeric DEFAULT 30 NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    due_date date NOT NULL,
    payment_status text DEFAULT 'Unpaid'::text NOT NULL,
    status text DEFAULT 'Draft'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.income_tax_records TO authenticated;
GRANT ALL ON public.income_tax_records TO service_role;


--
-- Name: inventory_purchase_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.inventory_purchase_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    purchase_id uuid NOT NULL,
    product_id uuid,
    product_name text NOT NULL,
    quantity numeric DEFAULT 0 NOT NULL,
    unit_cost numeric DEFAULT 0 NOT NULL,
    line_total numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.inventory_purchase_items TO authenticated;
GRANT ALL ON public.inventory_purchase_items TO service_role;


--
-- Name: inventory_purchases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.inventory_purchases (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    purchase_no text NOT NULL,
    supplier_id uuid,
    supplier_name text DEFAULT ''::text NOT NULL,
    warehouse_id uuid,
    purchase_date date DEFAULT CURRENT_DATE NOT NULL,
    total numeric DEFAULT 0 NOT NULL,
    notes text,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.inventory_purchases TO authenticated;
GRANT ALL ON public.inventory_purchases TO service_role;


--
-- Name: market_audiences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.market_audiences (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    region text,
    available_customers integer DEFAULT 0 NOT NULL,
    reach_customers integer DEFAULT 0 NOT NULL,
    channels text[] DEFAULT '{}'::text[] NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT market_audiences_available_customers_check CHECK ((available_customers >= 0)),
    CONSTRAINT market_audiences_reach_customers_check CHECK ((reach_customers >= 0)),
    CONSTRAINT market_audiences_reach_within_available CHECK ((reach_customers <= available_customers))
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.market_audiences TO authenticated;
GRANT ALL ON public.market_audiences TO service_role;


--
-- Name: marketing_activities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.marketing_activities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    activity_date date DEFAULT CURRENT_DATE NOT NULL,
    activity_group text DEFAULT 'content'::text NOT NULL,
    activity_type text NOT NULL,
    channel text,
    quantity numeric DEFAULT 1 NOT NULL,
    cost numeric DEFAULT 0 NOT NULL,
    owner_name text,
    campaign_id uuid,
    expense_id uuid,
    result text,
    notes text,
    attachment_path text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.marketing_activities TO authenticated;
GRANT ALL ON public.marketing_activities TO service_role;


--
-- Name: marketing_campaigns; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.marketing_campaigns (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    description text,
    budget numeric DEFAULT 0 NOT NULL,
    channel text DEFAULT 'sms'::text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    start_date date,
    end_date date,
    objective text,
    template_key text,
    audience_id uuid,
    segment text,
    content text,
    expected_customers integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.marketing_campaigns TO authenticated;
GRANT ALL ON public.marketing_campaigns TO service_role;


--
-- Name: marketing_reach; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.marketing_reach (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    period text NOT NULL,
    channel text NOT NULL,
    channel_id uuid,
    campaign_id uuid,
    reached integer DEFAULT 0 NOT NULL,
    contacted integer DEFAULT 0 NOT NULL,
    leads integer DEFAULT 0 NOT NULL,
    converted integer DEFAULT 0 NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.marketing_reach TO authenticated;
GRANT ALL ON public.marketing_reach TO service_role;


--
-- Name: paye_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.paye_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    period text NOT NULL,
    employees integer DEFAULT 0 NOT NULL,
    gross_pay numeric DEFAULT 0 NOT NULL,
    paye_amount numeric DEFAULT 0 NOT NULL,
    due_date date NOT NULL,
    payment_status text DEFAULT 'Unpaid'::text NOT NULL,
    status text DEFAULT 'Draft'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.paye_records TO authenticated;
GRANT ALL ON public.paye_records TO service_role;


--
-- Name: permission_catalog; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.permission_catalog (
    permission_key text NOT NULL,
    module text NOT NULL,
    action text NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT ON public.permission_catalog TO authenticated;
GRANT ALL ON public.permission_catalog TO service_role;


--
-- Name: product_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.product_categories TO authenticated;
GRANT ALL ON public.product_categories TO service_role;


--
-- Name: products; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.products (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    sku text,
    barcode text,
    category text,
    category_id uuid,
    supplier_id uuid,
    warehouse_id uuid,
    description text,
    image_path text,
    selling_price numeric DEFAULT 0 NOT NULL,
    cost_price numeric DEFAULT 0 NOT NULL,
    tax_rate numeric DEFAULT 18 NOT NULL,
    stock_quantity integer DEFAULT 0 NOT NULL,
    reorder_level integer DEFAULT 5 NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    low_stock_threshold integer,
    out_of_stock_threshold integer,
    expiry_warning_days integer
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.products TO authenticated;
GRANT ALL ON public.products TO service_role;


--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    full_name text,
    business_name text,
    phone text,
    status text DEFAULT 'active'::text NOT NULL,
    last_seen_at timestamp with time zone,
    business_type text,
    legal_form text,
    sector text,
    activities text[] DEFAULT '{}'::text[] NOT NULL,
    region text,
    size_category text,
    annual_turnover numeric,
    employee_count integer,
    does_import boolean DEFAULT false NOT NULL,
    does_export boolean DEFAULT false NOT NULL,
    tax_registrations text[] DEFAULT '{}'::text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    logo_path text,
    business_address text,
    business_email text,
    additional_phones text DEFAULT ''::text NOT NULL,
    tax_registration_number text,
    currency text DEFAULT 'TZS'::text NOT NULL,
    receipt_header text
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.profiles TO authenticated;
GRANT ALL ON public.profiles TO service_role;


--
-- Name: quotation_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.quotation_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    quotation_id uuid NOT NULL,
    product_id uuid,
    product_name text NOT NULL,
    quantity numeric DEFAULT 1 NOT NULL,
    unit_price numeric DEFAULT 0 NOT NULL,
    tax_amount numeric DEFAULT 0 NOT NULL,
    line_total numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.quotation_items TO authenticated;
GRANT ALL ON public.quotation_items TO service_role;


--
-- Name: quotations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.quotations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    quote_no text NOT NULL,
    customer_id uuid,
    customer_name text DEFAULT ''::text NOT NULL,
    quote_date date DEFAULT CURRENT_DATE NOT NULL,
    valid_until date,
    subtotal numeric DEFAULT 0 NOT NULL,
    tax_amount numeric DEFAULT 0 NOT NULL,
    discount_amount numeric DEFAULT 0 NOT NULL,
    total numeric DEFAULT 0 NOT NULL,
    notes text,
    status text DEFAULT 'Draft'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.quotations TO authenticated;
GRANT ALL ON public.quotations TO service_role;


--
-- Name: role_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.role_permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    role public.app_role NOT NULL,
    permission_key text NOT NULL,
    scope text DEFAULT 'ALL'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT role_permissions_scope_check CHECK ((scope = ANY (ARRAY['ALL'::text, 'BRANCH'::text, 'DEPARTMENT'::text, 'TEAM'::text, 'OWN'::text])))
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.role_permissions TO authenticated;
GRANT ALL ON public.role_permissions TO service_role;


--
-- Name: sale_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sale_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    sale_id uuid NOT NULL,
    product_id uuid,
    product_name text NOT NULL,
    quantity numeric DEFAULT 1 NOT NULL,
    unit_price numeric DEFAULT 0 NOT NULL,
    tax_amount numeric DEFAULT 0 NOT NULL,
    line_total numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sale_items TO authenticated;
GRANT ALL ON public.sale_items TO service_role;


--
-- Name: sales; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    invoice_number text NOT NULL,
    customer_id uuid,
    customer_name text,
    subtotal numeric DEFAULT 0 NOT NULL,
    tax_amount numeric DEFAULT 0 NOT NULL,
    discount_amount numeric DEFAULT 0 NOT NULL,
    total numeric DEFAULT 0 NOT NULL,
    amount_paid numeric DEFAULT 0 NOT NULL,
    payment_method text DEFAULT 'cash'::text NOT NULL,
    status text DEFAULT 'completed'::text NOT NULL,
    sale_date date DEFAULT CURRENT_DATE NOT NULL,
    due_date date,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sales TO authenticated;
GRANT ALL ON public.sales TO service_role;


--
-- Name: sales_order_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_order_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    order_id uuid NOT NULL,
    product_id uuid,
    product_name text NOT NULL,
    quantity numeric DEFAULT 1 NOT NULL,
    unit_price numeric DEFAULT 0 NOT NULL,
    tax_amount numeric DEFAULT 0 NOT NULL,
    line_total numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sales_order_items TO authenticated;
GRANT ALL ON public.sales_order_items TO service_role;


--
-- Name: sales_orders; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_orders (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    order_no text NOT NULL,
    customer_id uuid,
    customer_name text DEFAULT ''::text NOT NULL,
    order_date date DEFAULT CURRENT_DATE NOT NULL,
    delivery_date date,
    subtotal numeric DEFAULT 0 NOT NULL,
    tax_amount numeric DEFAULT 0 NOT NULL,
    discount_amount numeric DEFAULT 0 NOT NULL,
    total numeric DEFAULT 0 NOT NULL,
    notes text,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sales_orders TO authenticated;
GRANT ALL ON public.sales_orders TO service_role;


--
-- Name: sales_payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    sale_id uuid,
    invoice_number text,
    customer_name text DEFAULT ''::text NOT NULL,
    payment_date date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    method text DEFAULT 'cash'::text NOT NULL,
    reference text,
    notes text,
    status text DEFAULT 'Received'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sales_payments TO authenticated;
GRANT ALL ON public.sales_payments TO service_role;


--
-- Name: sales_return_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_return_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    return_id uuid NOT NULL,
    product_id uuid,
    product_name text NOT NULL,
    quantity numeric DEFAULT 1 NOT NULL,
    unit_price numeric DEFAULT 0 NOT NULL,
    line_total numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sales_return_items TO authenticated;
GRANT ALL ON public.sales_return_items TO service_role;


--
-- Name: sales_returns; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_returns (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    return_no text NOT NULL,
    sale_id uuid,
    invoice_number text,
    customer_name text DEFAULT ''::text NOT NULL,
    return_date date DEFAULT CURRENT_DATE NOT NULL,
    reason text,
    total numeric DEFAULT 0 NOT NULL,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sales_returns TO authenticated;
GRANT ALL ON public.sales_returns TO service_role;


--
-- Name: stock_movements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stock_movements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    product_id uuid,
    product_name text DEFAULT ''::text NOT NULL,
    type text NOT NULL,
    quantity numeric DEFAULT 0 NOT NULL,
    reference text,
    notes text,
    movement_date date DEFAULT CURRENT_DATE NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.stock_movements TO authenticated;
GRANT ALL ON public.stock_movements TO service_role;


--
-- Name: stock_transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stock_transfers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    product_id uuid,
    product_name text DEFAULT ''::text NOT NULL,
    from_warehouse_id uuid,
    from_warehouse text DEFAULT ''::text NOT NULL,
    to_warehouse_id uuid,
    to_warehouse text DEFAULT ''::text NOT NULL,
    quantity numeric DEFAULT 0 NOT NULL,
    notes text,
    transfer_date date DEFAULT CURRENT_DATE NOT NULL,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.stock_transfers TO authenticated;
GRANT ALL ON public.stock_transfers TO service_role;


--
-- Name: suppliers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.suppliers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    phone text,
    address text,
    notes text,
    status text DEFAULT 'Active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.suppliers TO authenticated;
GRANT ALL ON public.suppliers TO service_role;


--
-- Name: tax_documents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_documents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    category text,
    type text,
    size text,
    status text DEFAULT 'Pending'::text NOT NULL,
    uploaded_at date DEFAULT CURRENT_DATE NOT NULL,
    file_path text,
    file_url text,
    file_size bigint,
    sale_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tax_documents TO authenticated;
GRANT ALL ON public.tax_documents TO service_role;


--
-- Name: tax_expenses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_expenses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    description text NOT NULL,
    category text,
    date date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    deductible boolean DEFAULT true NOT NULL,
    receipt boolean DEFAULT false NOT NULL,
    tax_period text NOT NULL,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    item text,
    vat_amount numeric DEFAULT 0 NOT NULL,
    payee text,
    supplier_id uuid,
    payment_method text,
    reference text,
    notes text,
    attachment_path text,
    branch text,
    campaign_id uuid,
    is_recurring boolean DEFAULT false NOT NULL,
    frequency text DEFAULT 'one_time'::text NOT NULL,
    next_due_date date,
    recurring_parent_id uuid
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tax_expenses TO authenticated;
GRANT ALL ON public.tax_expenses TO service_role;


--
-- Name: tax_imports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_imports (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    type text,
    rows_count integer DEFAULT 0 NOT NULL,
    duplicates integer DEFAULT 0 NOT NULL,
    errors integer DEFAULT 0 NOT NULL,
    status text DEFAULT 'Completed'::text NOT NULL,
    imported_at date DEFAULT CURRENT_DATE NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tax_imports TO authenticated;
GRANT ALL ON public.tax_imports TO service_role;


--
-- Name: tax_purchases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_purchases (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    supplier text NOT NULL,
    date date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    deductible boolean DEFAULT true NOT NULL,
    category text,
    attachment boolean DEFAULT false NOT NULL,
    tax_period text NOT NULL,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tax_purchases TO authenticated;
GRANT ALL ON public.tax_purchases TO service_role;


--
-- Name: tax_sales; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_sales (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    reference text NOT NULL,
    customer text NOT NULL,
    date date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    vat numeric DEFAULT 0 NOT NULL,
    tax_period text NOT NULL,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tax_sales TO authenticated;
GRANT ALL ON public.tax_sales TO service_role;


--
-- Name: tax_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_settings (
    user_id uuid DEFAULT auth.uid() NOT NULL,
    tax_rate numeric DEFAULT 30 NOT NULL,
    projected_annual_profit numeric DEFAULT 0 NOT NULL,
    reminders_off text[] DEFAULT '{}'::text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tax_settings TO authenticated;
GRANT ALL ON public.tax_settings TO service_role;


--
-- Name: user_permission_overrides; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_permission_overrides (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    permission_key text NOT NULL,
    effect text NOT NULL,
    scope text DEFAULT 'ALL'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_permission_overrides_effect_check CHECK ((effect = ANY (ARRAY['allow'::text, 'deny'::text]))),
    CONSTRAINT user_permission_overrides_scope_check CHECK ((scope = ANY (ARRAY['ALL'::text, 'BRANCH'::text, 'DEPARTMENT'::text, 'TEAM'::text, 'OWN'::text])))
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_permission_overrides TO authenticated;
GRANT ALL ON public.user_permission_overrides TO service_role;


--
-- Name: user_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    role public.app_role NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_roles TO authenticated;
GRANT ALL ON public.user_roles TO service_role;


--
-- Name: vat_returns; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vat_returns (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    period text NOT NULL,
    output_vat numeric DEFAULT 0 NOT NULL,
    input_vat numeric DEFAULT 0 NOT NULL,
    payable numeric DEFAULT 0 NOT NULL,
    due_date date NOT NULL,
    payment_status text DEFAULT 'Unpaid'::text NOT NULL,
    status text DEFAULT 'Draft'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.vat_returns TO authenticated;
GRANT ALL ON public.vat_returns TO service_role;


--
-- Name: warehouses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.warehouses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    location text,
    manager text,
    capacity integer DEFAULT 0 NOT NULL,
    status text DEFAULT 'Active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.warehouses TO authenticated;
GRANT ALL ON public.warehouses TO service_role;


--
-- Name: withholding_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.withholding_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid(),
    name text NOT NULL,
    certificate text,
    type text,
    date date DEFAULT CURRENT_DATE NOT NULL,
    period text NOT NULL,
    due_date date NOT NULL,
    amount numeric DEFAULT 0 NOT NULL,
    payment_status text DEFAULT 'Unpaid'::text NOT NULL,
    status text DEFAULT 'Pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.withholding_records TO authenticated;
GRANT ALL ON public.withholding_records TO service_role;


--
-- Name: admin_audit_logs admin_audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_audit_logs
    ADD CONSTRAINT admin_audit_logs_pkey PRIMARY KEY (id);


--
-- Name: business_characteristics business_characteristics_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.business_characteristics
    ADD CONSTRAINT business_characteristics_pkey PRIMARY KEY (business_id);


--
-- Name: business_locations business_locations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.business_locations
    ADD CONSTRAINT business_locations_pkey PRIMARY KEY (id);


--
-- Name: business_settings business_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.business_settings
    ADD CONSTRAINT business_settings_pkey PRIMARY KEY (user_id, setting_key);


--
-- Name: business_subscription business_subscription_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.business_subscription
    ADD CONSTRAINT business_subscription_pkey PRIMARY KEY (business_id);


--
-- Name: campaign_results campaign_results_campaign_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_results
    ADD CONSTRAINT campaign_results_campaign_id_key UNIQUE (campaign_id);


--
-- Name: campaign_results campaign_results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_results
    ADD CONSTRAINT campaign_results_pkey PRIMARY KEY (id);


--
-- Name: campaign_share_plan campaign_share_plan_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_share_plan
    ADD CONSTRAINT campaign_share_plan_pkey PRIMARY KEY (id);


--
-- Name: capital_assets capital_assets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT capital_assets_pkey PRIMARY KEY (id);


--
-- Name: compliance_evidence compliance_evidence_obligation_id_document_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_evidence
    ADD CONSTRAINT compliance_evidence_obligation_id_document_id_key UNIQUE (obligation_id, document_id);


--
-- Name: compliance_evidence compliance_evidence_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_evidence
    ADD CONSTRAINT compliance_evidence_pkey PRIMARY KEY (id);


--
-- Name: compliance_licences compliance_licences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_licences
    ADD CONSTRAINT compliance_licences_pkey PRIMARY KEY (id);


--
-- Name: compliance_obligations compliance_obligations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_obligations
    ADD CONSTRAINT compliance_obligations_pkey PRIMARY KEY (id);


--
-- Name: compliance_rules compliance_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_rules
    ADD CONSTRAINT compliance_rules_pkey PRIMARY KEY (id);


--
-- Name: customer_channels customer_channels_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_channels
    ADD CONSTRAINT customer_channels_pkey PRIMARY KEY (id);


--
-- Name: customer_interactions customer_interactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_interactions
    ADD CONSTRAINT customer_interactions_pkey PRIMARY KEY (id);


--
-- Name: customers customers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_pkey PRIMARY KEY (id);


--
-- Name: employees employees_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.employees
    ADD CONSTRAINT employees_pkey PRIMARY KEY (id);


--
-- Name: expense_categories expense_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_categories
    ADD CONSTRAINT expense_categories_pkey PRIMARY KEY (id);


--
-- Name: expenses expenses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT expenses_pkey PRIMARY KEY (id);


--
-- Name: finance_accounts finance_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_accounts
    ADD CONSTRAINT finance_accounts_pkey PRIMARY KEY (id);


--
-- Name: finance_audit_logs finance_audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_audit_logs
    ADD CONSTRAINT finance_audit_logs_pkey PRIMARY KEY (id);


--
-- Name: finance_payments finance_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_pkey PRIMARY KEY (id);


--
-- Name: finance_transfers finance_transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_transfers
    ADD CONSTRAINT finance_transfers_pkey PRIMARY KEY (id);


--
-- Name: income_tax_records income_tax_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.income_tax_records
    ADD CONSTRAINT income_tax_records_pkey PRIMARY KEY (id);


--
-- Name: inventory_purchase_items inventory_purchase_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory_purchase_items
    ADD CONSTRAINT inventory_purchase_items_pkey PRIMARY KEY (id);


--
-- Name: inventory_purchases inventory_purchases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory_purchases
    ADD CONSTRAINT inventory_purchases_pkey PRIMARY KEY (id);


--
-- Name: market_audiences market_audiences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.market_audiences
    ADD CONSTRAINT market_audiences_pkey PRIMARY KEY (id);


--
-- Name: marketing_activities marketing_activities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_activities
    ADD CONSTRAINT marketing_activities_pkey PRIMARY KEY (id);


--
-- Name: marketing_campaigns marketing_campaigns_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_campaigns
    ADD CONSTRAINT marketing_campaigns_pkey PRIMARY KEY (id);


--
-- Name: marketing_reach marketing_reach_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_reach
    ADD CONSTRAINT marketing_reach_pkey PRIMARY KEY (id);


--
-- Name: paye_records paye_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paye_records
    ADD CONSTRAINT paye_records_pkey PRIMARY KEY (id);


--
-- Name: permission_catalog permission_catalog_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permission_catalog
    ADD CONSTRAINT permission_catalog_pkey PRIMARY KEY (permission_key);


--
-- Name: product_categories product_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_categories
    ADD CONSTRAINT product_categories_pkey PRIMARY KEY (id);


--
-- Name: products products_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: quotation_items quotation_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotation_items
    ADD CONSTRAINT quotation_items_pkey PRIMARY KEY (id);


--
-- Name: quotations quotations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotations
    ADD CONSTRAINT quotations_pkey PRIMARY KEY (id);


--
-- Name: role_permissions role_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_pkey PRIMARY KEY (id);


--
-- Name: role_permissions role_permissions_role_permission_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_role_permission_key_key UNIQUE (role, permission_key);


--
-- Name: sale_items sale_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_pkey PRIMARY KEY (id);


--
-- Name: sales_order_items sales_order_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_order_items
    ADD CONSTRAINT sales_order_items_pkey PRIMARY KEY (id);


--
-- Name: sales_orders sales_orders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_orders
    ADD CONSTRAINT sales_orders_pkey PRIMARY KEY (id);


--
-- Name: sales_payments sales_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_payments
    ADD CONSTRAINT sales_payments_pkey PRIMARY KEY (id);


--
-- Name: sales sales_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_pkey PRIMARY KEY (id);


--
-- Name: sales_return_items sales_return_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_return_items
    ADD CONSTRAINT sales_return_items_pkey PRIMARY KEY (id);


--
-- Name: sales_returns sales_returns_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_returns
    ADD CONSTRAINT sales_returns_pkey PRIMARY KEY (id);


--
-- Name: stock_movements stock_movements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT stock_movements_pkey PRIMARY KEY (id);


--
-- Name: stock_transfers stock_transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_transfers
    ADD CONSTRAINT stock_transfers_pkey PRIMARY KEY (id);


--
-- Name: suppliers suppliers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.suppliers
    ADD CONSTRAINT suppliers_pkey PRIMARY KEY (id);


--
-- Name: tax_documents tax_documents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_documents
    ADD CONSTRAINT tax_documents_pkey PRIMARY KEY (id);


--
-- Name: tax_expenses tax_expenses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_expenses
    ADD CONSTRAINT tax_expenses_pkey PRIMARY KEY (id);


--
-- Name: tax_imports tax_imports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_imports
    ADD CONSTRAINT tax_imports_pkey PRIMARY KEY (id);


--
-- Name: tax_purchases tax_purchases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_purchases
    ADD CONSTRAINT tax_purchases_pkey PRIMARY KEY (id);


--
-- Name: tax_sales tax_sales_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_sales
    ADD CONSTRAINT tax_sales_pkey PRIMARY KEY (id);


--
-- Name: tax_settings tax_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_settings
    ADD CONSTRAINT tax_settings_pkey PRIMARY KEY (user_id);


--
-- Name: user_permission_overrides user_permission_overrides_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_permission_overrides
    ADD CONSTRAINT user_permission_overrides_pkey PRIMARY KEY (id);


--
-- Name: user_permission_overrides user_permission_overrides_user_id_permission_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_permission_overrides
    ADD CONSTRAINT user_permission_overrides_user_id_permission_key_key UNIQUE (user_id, permission_key);


--
-- Name: user_roles user_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (id);


--
-- Name: user_roles user_roles_user_id_role_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_role_key UNIQUE (user_id, role);


--
-- Name: vat_returns vat_returns_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vat_returns
    ADD CONSTRAINT vat_returns_pkey PRIMARY KEY (id);


--
-- Name: warehouses warehouses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.warehouses
    ADD CONSTRAINT warehouses_pkey PRIMARY KEY (id);


--
-- Name: withholding_records withholding_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.withholding_records
    ADD CONSTRAINT withholding_records_pkey PRIMARY KEY (id);


--
-- Name: admin_audit_logs_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX admin_audit_logs_created_idx ON public.admin_audit_logs USING btree (created_at DESC);


--
-- Name: business_locations_user_name_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX business_locations_user_name_idx ON public.business_locations USING btree (user_id, name, id);


--
-- Name: campaign_results_campaign_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX campaign_results_campaign_idx ON public.campaign_results USING btree (campaign_id);


--
-- Name: campaign_share_plan_campaign_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX campaign_share_plan_campaign_idx ON public.campaign_share_plan USING btree (campaign_id);


--
-- Name: campaign_share_plan_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX campaign_share_plan_date_idx ON public.campaign_share_plan USING btree (publish_date);


--
-- Name: customer_interactions_customer_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX customer_interactions_customer_idx ON public.customer_interactions USING btree (customer_id, occurred_at DESC);


--
-- Name: customers_campaign_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX customers_campaign_idx ON public.customers USING btree (acquired_campaign_id);


--
-- Name: customers_follow_up_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX customers_follow_up_idx ON public.customers USING btree (user_id, next_follow_up);


--
-- Name: customers_lifecycle_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX customers_lifecycle_idx ON public.customers USING btree (user_id, lifecycle_stage);


--
-- Name: customers_segment_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX customers_segment_idx ON public.customers USING btree (segment);


--
-- Name: expense_categories_user_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX expense_categories_user_idx ON public.expense_categories USING btree (user_id);


--
-- Name: idx_campaign_results_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_campaign_results_user ON public.campaign_results USING btree (user_id);


--
-- Name: idx_campaign_share_plan_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_campaign_share_plan_user ON public.campaign_share_plan USING btree (user_id);


--
-- Name: idx_capital_assets_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_capital_assets_user ON public.capital_assets USING btree (user_id);


--
-- Name: idx_compliance_evidence_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_compliance_evidence_user ON public.compliance_evidence USING btree (user_id);


--
-- Name: idx_compliance_licences_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_compliance_licences_user ON public.compliance_licences USING btree (user_id);


--
-- Name: idx_compliance_obligations_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_compliance_obligations_user ON public.compliance_obligations USING btree (user_id);


--
-- Name: idx_compliance_rules_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_compliance_rules_user ON public.compliance_rules USING btree (user_id);


--
-- Name: idx_customer_channels_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_customer_channels_user ON public.customer_channels USING btree (user_id);


--
-- Name: idx_customers_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_customers_user ON public.customers USING btree (user_id);


--
-- Name: idx_employees_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_employees_user ON public.employees USING btree (user_id);


--
-- Name: idx_expenses_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_expenses_user ON public.expenses USING btree (user_id);


--
-- Name: idx_finance_accounts_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_finance_accounts_user ON public.finance_accounts USING btree (user_id);


--
-- Name: idx_finance_audit_logs_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_finance_audit_logs_user ON public.finance_audit_logs USING btree (user_id);


--
-- Name: idx_finance_payments_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_finance_payments_user ON public.finance_payments USING btree (user_id);


--
-- Name: idx_finance_transfers_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_finance_transfers_user ON public.finance_transfers USING btree (user_id);


--
-- Name: idx_income_tax_records_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_income_tax_records_user ON public.income_tax_records USING btree (user_id);


--
-- Name: idx_inventory_purchase_items_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_inventory_purchase_items_user ON public.inventory_purchase_items USING btree (user_id);


--
-- Name: idx_inventory_purchases_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_inventory_purchases_user ON public.inventory_purchases USING btree (user_id);


--
-- Name: idx_market_audiences_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_market_audiences_user ON public.market_audiences USING btree (user_id);


--
-- Name: idx_marketing_campaigns_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_marketing_campaigns_user ON public.marketing_campaigns USING btree (user_id);


--
-- Name: idx_paye_records_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paye_records_user ON public.paye_records USING btree (user_id);


--
-- Name: idx_product_categories_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_product_categories_user ON public.product_categories USING btree (user_id);


--
-- Name: idx_products_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_products_user ON public.products USING btree (user_id);


--
-- Name: idx_quotation_items_quotation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_quotation_items_quotation ON public.quotation_items USING btree (quotation_id);


--
-- Name: idx_quotation_items_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_quotation_items_user ON public.quotation_items USING btree (user_id);


--
-- Name: idx_quotations_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_quotations_user ON public.quotations USING btree (user_id);


--
-- Name: idx_sale_items_sale; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sale_items_sale ON public.sale_items USING btree (sale_id);


--
-- Name: idx_sale_items_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sale_items_user ON public.sale_items USING btree (user_id);


--
-- Name: idx_sales_customer; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_customer ON public.sales USING btree (customer_id);


--
-- Name: idx_sales_order_items_order; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_order_items_order ON public.sales_order_items USING btree (order_id);


--
-- Name: idx_sales_order_items_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_order_items_user ON public.sales_order_items USING btree (user_id);


--
-- Name: idx_sales_orders_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_orders_user ON public.sales_orders USING btree (user_id);


--
-- Name: idx_sales_payments_sale; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_payments_sale ON public.sales_payments USING btree (sale_id);


--
-- Name: idx_sales_payments_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_payments_user ON public.sales_payments USING btree (user_id);


--
-- Name: idx_sales_return_items_return; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_return_items_return ON public.sales_return_items USING btree (return_id);


--
-- Name: idx_sales_return_items_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_return_items_user ON public.sales_return_items USING btree (user_id);


--
-- Name: idx_sales_returns_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_returns_user ON public.sales_returns USING btree (user_id);


--
-- Name: idx_sales_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_user ON public.sales USING btree (user_id);


--
-- Name: idx_stock_movements_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_stock_movements_user ON public.stock_movements USING btree (user_id);


--
-- Name: idx_stock_transfers_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_stock_transfers_user ON public.stock_transfers USING btree (user_id);


--
-- Name: idx_suppliers_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_suppliers_user ON public.suppliers USING btree (user_id);


--
-- Name: idx_tax_documents_sale_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_documents_sale_id ON public.tax_documents USING btree (sale_id);


--
-- Name: idx_tax_documents_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_documents_user ON public.tax_documents USING btree (user_id);


--
-- Name: idx_tax_expenses_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_expenses_user ON public.tax_expenses USING btree (user_id);


--
-- Name: idx_tax_imports_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_imports_user ON public.tax_imports USING btree (user_id);


--
-- Name: idx_tax_purchases_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_purchases_user ON public.tax_purchases USING btree (user_id);


--
-- Name: idx_tax_sales_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_sales_user ON public.tax_sales USING btree (user_id);


--
-- Name: idx_tax_settings_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tax_settings_user ON public.tax_settings USING btree (user_id);


--
-- Name: idx_vat_returns_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_vat_returns_user ON public.vat_returns USING btree (user_id);


--
-- Name: idx_warehouses_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_warehouses_user ON public.warehouses USING btree (user_id);


--
-- Name: idx_withholding_records_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_withholding_records_user ON public.withholding_records USING btree (user_id);


--
-- Name: market_audiences_user_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX market_audiences_user_idx ON public.market_audiences USING btree (user_id);


--
-- Name: marketing_activities_user_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX marketing_activities_user_date_idx ON public.marketing_activities USING btree (user_id, activity_date DESC);


--
-- Name: marketing_reach_user_period_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX marketing_reach_user_period_idx ON public.marketing_reach USING btree (user_id, period);


--
-- Name: role_permissions_role_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX role_permissions_role_idx ON public.role_permissions USING btree (role);


--
-- Name: sales_owner_date_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sales_owner_date_status_idx ON public.sales USING btree (user_id, sale_date, status);


--
-- Name: tax_expenses_campaign_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX tax_expenses_campaign_idx ON public.tax_expenses USING btree (campaign_id);


--
-- Name: tax_expenses_recurring_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX tax_expenses_recurring_idx ON public.tax_expenses USING btree (user_id, is_recurring, next_due_date);


--
-- Name: business_locations business_locations_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER business_locations_updated_at BEFORE UPDATE ON public.business_locations FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: business_settings trg_business_settings_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_business_settings_updated BEFORE UPDATE ON public.business_settings FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: campaign_results trg_campaign_results_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_campaign_results_updated BEFORE UPDATE ON public.campaign_results FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: campaign_share_plan trg_campaign_share_plan_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_campaign_share_plan_updated BEFORE UPDATE ON public.campaign_share_plan FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: capital_assets trg_capital_assets_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_capital_assets_updated BEFORE UPDATE ON public.capital_assets FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: compliance_evidence trg_compliance_evidence_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_compliance_evidence_updated BEFORE UPDATE ON public.compliance_evidence FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: compliance_licences trg_compliance_licences_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_compliance_licences_updated BEFORE UPDATE ON public.compliance_licences FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: compliance_obligations trg_compliance_obligations_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_compliance_obligations_updated BEFORE UPDATE ON public.compliance_obligations FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: compliance_rules trg_compliance_rules_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_compliance_rules_updated BEFORE UPDATE ON public.compliance_rules FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: customer_channels trg_customer_channels_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_customer_channels_updated BEFORE UPDATE ON public.customer_channels FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: customer_interactions trg_customer_interactions_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_customer_interactions_updated BEFORE UPDATE ON public.customer_interactions FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: customers trg_customers_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_customers_updated BEFORE UPDATE ON public.customers FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: employees trg_employees_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_employees_updated BEFORE UPDATE ON public.employees FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: expense_categories trg_expense_categories_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_expense_categories_updated BEFORE UPDATE ON public.expense_categories FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: expenses trg_expenses_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_expenses_updated BEFORE UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: finance_accounts trg_finance_accounts_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_finance_accounts_updated BEFORE UPDATE ON public.finance_accounts FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: finance_audit_logs trg_finance_audit_logs_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_finance_audit_logs_updated BEFORE UPDATE ON public.finance_audit_logs FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: finance_payments trg_finance_payments_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_finance_payments_updated BEFORE UPDATE ON public.finance_payments FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: finance_transfers trg_finance_transfers_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_finance_transfers_updated BEFORE UPDATE ON public.finance_transfers FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: income_tax_records trg_income_tax_records_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_income_tax_records_updated BEFORE UPDATE ON public.income_tax_records FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: inventory_purchase_items trg_inventory_purchase_items_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_inventory_purchase_items_updated BEFORE UPDATE ON public.inventory_purchase_items FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: inventory_purchases trg_inventory_purchases_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_inventory_purchases_updated BEFORE UPDATE ON public.inventory_purchases FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: market_audiences trg_market_audiences_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_market_audiences_updated BEFORE UPDATE ON public.market_audiences FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: marketing_activities trg_marketing_activities_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_marketing_activities_updated BEFORE UPDATE ON public.marketing_activities FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: marketing_campaigns trg_marketing_campaigns_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_marketing_campaigns_updated BEFORE UPDATE ON public.marketing_campaigns FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: marketing_reach trg_marketing_reach_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_marketing_reach_updated BEFORE UPDATE ON public.marketing_reach FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: paye_records trg_paye_records_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_paye_records_updated BEFORE UPDATE ON public.paye_records FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: product_categories trg_product_categories_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_product_categories_updated BEFORE UPDATE ON public.product_categories FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: products trg_products_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_products_updated BEFORE UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: profiles trg_profiles_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_profiles_updated BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: quotation_items trg_quotation_items_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_quotation_items_updated BEFORE UPDATE ON public.quotation_items FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: quotations trg_quotations_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_quotations_updated BEFORE UPDATE ON public.quotations FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sale_items trg_sale_items_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sale_items_updated BEFORE UPDATE ON public.sale_items FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sales_order_items trg_sales_order_items_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_order_items_updated BEFORE UPDATE ON public.sales_order_items FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sales_orders trg_sales_orders_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_orders_updated BEFORE UPDATE ON public.sales_orders FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sales_payments trg_sales_payments_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_payments_updated BEFORE UPDATE ON public.sales_payments FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sales_return_items trg_sales_return_items_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_return_items_updated BEFORE UPDATE ON public.sales_return_items FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sales_returns trg_sales_returns_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_returns_updated BEFORE UPDATE ON public.sales_returns FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: sales trg_sales_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_updated BEFORE UPDATE ON public.sales FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: stock_movements trg_stock_movements_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_stock_movements_updated BEFORE UPDATE ON public.stock_movements FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: stock_transfers trg_stock_transfers_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_stock_transfers_updated BEFORE UPDATE ON public.stock_transfers FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: suppliers trg_suppliers_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_suppliers_updated BEFORE UPDATE ON public.suppliers FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: tax_documents trg_tax_documents_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_tax_documents_updated BEFORE UPDATE ON public.tax_documents FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: tax_expenses trg_tax_expenses_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_tax_expenses_updated BEFORE UPDATE ON public.tax_expenses FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: tax_imports trg_tax_imports_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_tax_imports_updated BEFORE UPDATE ON public.tax_imports FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: tax_purchases trg_tax_purchases_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_tax_purchases_updated BEFORE UPDATE ON public.tax_purchases FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: tax_sales trg_tax_sales_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_tax_sales_updated BEFORE UPDATE ON public.tax_sales FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: tax_settings trg_tax_settings_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_tax_settings_updated BEFORE UPDATE ON public.tax_settings FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: vat_returns trg_vat_returns_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_vat_returns_updated BEFORE UPDATE ON public.vat_returns FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: warehouses trg_warehouses_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_warehouses_updated BEFORE UPDATE ON public.warehouses FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: withholding_records trg_withholding_records_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_withholding_records_updated BEFORE UPDATE ON public.withholding_records FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: campaign_results campaign_results_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_results
    ADD CONSTRAINT campaign_results_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.marketing_campaigns(id) ON DELETE CASCADE;


--
-- Name: campaign_share_plan campaign_share_plan_audience_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_share_plan
    ADD CONSTRAINT campaign_share_plan_audience_id_fkey FOREIGN KEY (audience_id) REFERENCES public.market_audiences(id) ON DELETE SET NULL;


--
-- Name: campaign_share_plan campaign_share_plan_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_share_plan
    ADD CONSTRAINT campaign_share_plan_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.marketing_campaigns(id) ON DELETE CASCADE;


--
-- Name: campaign_share_plan campaign_share_plan_channel_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.campaign_share_plan
    ADD CONSTRAINT campaign_share_plan_channel_id_fkey FOREIGN KEY (channel_id) REFERENCES public.customer_channels(id) ON DELETE SET NULL;


--
-- Name: compliance_evidence compliance_evidence_document_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_evidence
    ADD CONSTRAINT compliance_evidence_document_id_fkey FOREIGN KEY (document_id) REFERENCES public.tax_documents(id) ON DELETE CASCADE;


--
-- Name: compliance_evidence compliance_evidence_obligation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_evidence
    ADD CONSTRAINT compliance_evidence_obligation_id_fkey FOREIGN KEY (obligation_id) REFERENCES public.compliance_obligations(id) ON DELETE CASCADE;


--
-- Name: compliance_licences compliance_licences_document_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_licences
    ADD CONSTRAINT compliance_licences_document_id_fkey FOREIGN KEY (document_id) REFERENCES public.tax_documents(id) ON DELETE SET NULL;


--
-- Name: compliance_licences compliance_licences_obligation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_licences
    ADD CONSTRAINT compliance_licences_obligation_id_fkey FOREIGN KEY (obligation_id) REFERENCES public.compliance_obligations(id) ON DELETE SET NULL;


--
-- Name: compliance_obligations compliance_obligations_document_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_obligations
    ADD CONSTRAINT compliance_obligations_document_id_fkey FOREIGN KEY (document_id) REFERENCES public.tax_documents(id) ON DELETE SET NULL;


--
-- Name: compliance_obligations compliance_obligations_rule_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.compliance_obligations
    ADD CONSTRAINT compliance_obligations_rule_id_fkey FOREIGN KEY (rule_id) REFERENCES public.compliance_rules(id) ON DELETE SET NULL;


--
-- Name: customer_interactions customer_interactions_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customer_interactions
    ADD CONSTRAINT customer_interactions_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE CASCADE;


--
-- Name: customers customers_acquired_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_acquired_campaign_id_fkey FOREIGN KEY (acquired_campaign_id) REFERENCES public.marketing_campaigns(id) ON DELETE SET NULL;


--
-- Name: customers customers_audience_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_audience_id_fkey FOREIGN KEY (audience_id) REFERENCES public.market_audiences(id) ON DELETE SET NULL;


--
-- Name: customers customers_channel_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_channel_id_fkey FOREIGN KEY (channel_id) REFERENCES public.customer_channels(id) ON DELETE SET NULL;


--
-- Name: customers customers_converted_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_converted_sale_id_fkey FOREIGN KEY (converted_sale_id) REFERENCES public.sales(id) ON DELETE SET NULL;


--
-- Name: finance_payments finance_payments_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;


--
-- Name: finance_payments finance_payments_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE SET NULL;


--
-- Name: finance_payments finance_payments_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(id) ON DELETE SET NULL;


--
-- Name: finance_transfers finance_transfers_from_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_transfers
    ADD CONSTRAINT finance_transfers_from_account_id_fkey FOREIGN KEY (from_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;


--
-- Name: finance_transfers finance_transfers_to_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.finance_transfers
    ADD CONSTRAINT finance_transfers_to_account_id_fkey FOREIGN KEY (to_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;


--
-- Name: inventory_purchase_items inventory_purchase_items_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory_purchase_items
    ADD CONSTRAINT inventory_purchase_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: inventory_purchase_items inventory_purchase_items_purchase_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory_purchase_items
    ADD CONSTRAINT inventory_purchase_items_purchase_id_fkey FOREIGN KEY (purchase_id) REFERENCES public.inventory_purchases(id) ON DELETE CASCADE;


--
-- Name: inventory_purchases inventory_purchases_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory_purchases
    ADD CONSTRAINT inventory_purchases_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(id) ON DELETE SET NULL;


--
-- Name: inventory_purchases inventory_purchases_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory_purchases
    ADD CONSTRAINT inventory_purchases_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES public.warehouses(id) ON DELETE SET NULL;


--
-- Name: marketing_activities marketing_activities_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_activities
    ADD CONSTRAINT marketing_activities_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.marketing_campaigns(id) ON DELETE SET NULL;


--
-- Name: marketing_activities marketing_activities_expense_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_activities
    ADD CONSTRAINT marketing_activities_expense_id_fkey FOREIGN KEY (expense_id) REFERENCES public.tax_expenses(id) ON DELETE SET NULL;


--
-- Name: marketing_campaigns marketing_campaigns_audience_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_campaigns
    ADD CONSTRAINT marketing_campaigns_audience_id_fkey FOREIGN KEY (audience_id) REFERENCES public.market_audiences(id) ON DELETE SET NULL;


--
-- Name: marketing_reach marketing_reach_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_reach
    ADD CONSTRAINT marketing_reach_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.marketing_campaigns(id) ON DELETE SET NULL;


--
-- Name: marketing_reach marketing_reach_channel_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.marketing_reach
    ADD CONSTRAINT marketing_reach_channel_id_fkey FOREIGN KEY (channel_id) REFERENCES public.customer_channels(id) ON DELETE SET NULL;


--
-- Name: products products_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.product_categories(id) ON DELETE SET NULL;


--
-- Name: products products_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(id) ON DELETE SET NULL;


--
-- Name: products products_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES public.warehouses(id) ON DELETE SET NULL;


--
-- Name: quotation_items quotation_items_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotation_items
    ADD CONSTRAINT quotation_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: quotation_items quotation_items_quotation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotation_items
    ADD CONSTRAINT quotation_items_quotation_id_fkey FOREIGN KEY (quotation_id) REFERENCES public.quotations(id) ON DELETE CASCADE;


--
-- Name: quotations quotations_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotations
    ADD CONSTRAINT quotations_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE SET NULL;


--
-- Name: role_permissions role_permissions_permission_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_permission_key_fkey FOREIGN KEY (permission_key) REFERENCES public.permission_catalog(permission_key) ON DELETE CASCADE;


--
-- Name: sale_items sale_items_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: sale_items sale_items_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sale_items
    ADD CONSTRAINT sale_items_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES public.sales(id) ON DELETE CASCADE;


--
-- Name: sales sales_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE SET NULL;


--
-- Name: sales_order_items sales_order_items_order_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_order_items
    ADD CONSTRAINT sales_order_items_order_id_fkey FOREIGN KEY (order_id) REFERENCES public.sales_orders(id) ON DELETE CASCADE;


--
-- Name: sales_order_items sales_order_items_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_order_items
    ADD CONSTRAINT sales_order_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: sales_orders sales_orders_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_orders
    ADD CONSTRAINT sales_orders_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE SET NULL;


--
-- Name: sales_payments sales_payments_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_payments
    ADD CONSTRAINT sales_payments_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES public.sales(id) ON DELETE SET NULL;


--
-- Name: sales_return_items sales_return_items_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_return_items
    ADD CONSTRAINT sales_return_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: sales_return_items sales_return_items_return_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_return_items
    ADD CONSTRAINT sales_return_items_return_id_fkey FOREIGN KEY (return_id) REFERENCES public.sales_returns(id) ON DELETE CASCADE;


--
-- Name: sales_returns sales_returns_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_returns
    ADD CONSTRAINT sales_returns_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES public.sales(id) ON DELETE SET NULL;


--
-- Name: stock_movements stock_movements_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_movements
    ADD CONSTRAINT stock_movements_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: stock_transfers stock_transfers_from_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_transfers
    ADD CONSTRAINT stock_transfers_from_warehouse_id_fkey FOREIGN KEY (from_warehouse_id) REFERENCES public.warehouses(id) ON DELETE SET NULL;


--
-- Name: stock_transfers stock_transfers_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_transfers
    ADD CONSTRAINT stock_transfers_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: stock_transfers stock_transfers_to_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stock_transfers
    ADD CONSTRAINT stock_transfers_to_warehouse_id_fkey FOREIGN KEY (to_warehouse_id) REFERENCES public.warehouses(id) ON DELETE SET NULL;


--
-- Name: tax_documents tax_documents_sale_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_documents
    ADD CONSTRAINT tax_documents_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES public.tax_sales(id) ON DELETE SET NULL;


--
-- Name: tax_expenses tax_expenses_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_expenses
    ADD CONSTRAINT tax_expenses_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.marketing_campaigns(id) ON DELETE SET NULL;


--
-- Name: tax_expenses tax_expenses_recurring_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_expenses
    ADD CONSTRAINT tax_expenses_recurring_parent_id_fkey FOREIGN KEY (recurring_parent_id) REFERENCES public.tax_expenses(id) ON DELETE SET NULL;


--
-- Name: tax_expenses tax_expenses_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_expenses
    ADD CONSTRAINT tax_expenses_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(id) ON DELETE SET NULL;


--
-- Name: user_permission_overrides user_permission_overrides_permission_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_permission_overrides
    ADD CONSTRAINT user_permission_overrides_permission_key_fkey FOREIGN KEY (permission_key) REFERENCES public.permission_catalog(permission_key) ON DELETE CASCADE;


--
-- Name: business_locations Owners create locations; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Owners create locations" ON public.business_locations FOR INSERT TO authenticated WITH CHECK ((user_id = ( SELECT (select auth.uid()) AS uid)));


--
-- Name: business_locations Owners delete locations; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Owners delete locations" ON public.business_locations FOR DELETE TO authenticated USING ((user_id = ( SELECT (select auth.uid()) AS uid)));


--
-- Name: business_locations Owners read locations; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Owners read locations" ON public.business_locations FOR SELECT TO authenticated USING ((user_id = ( SELECT (select auth.uid()) AS uid)));


--
-- Name: business_locations Owners update locations; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Owners update locations" ON public.business_locations FOR UPDATE TO authenticated USING ((user_id = ( SELECT (select auth.uid()) AS uid))) WITH CHECK ((user_id = ( SELECT (select auth.uid()) AS uid)));


--
-- Name: admin_audit_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: user_permission_overrides admins manage overrides; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admins manage overrides" ON public.user_permission_overrides TO authenticated USING (public.has_role((select auth.uid()), 'admin'::public.app_role)) WITH CHECK (public.has_role((select auth.uid()), 'admin'::public.app_role));


--
-- Name: role_permissions admins manage role permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admins manage role permissions" ON public.role_permissions TO authenticated USING (public.has_role((select auth.uid()), 'admin'::public.app_role)) WITH CHECK (public.has_role((select auth.uid()), 'admin'::public.app_role));


--
-- Name: user_roles admins manage roles; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admins manage roles" ON public.user_roles TO authenticated USING (public.has_role((select auth.uid()), 'admin'::public.app_role)) WITH CHECK (public.has_role((select auth.uid()), 'admin'::public.app_role));


--
-- Name: admin_audit_logs append own audit logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "append own audit logs" ON public.admin_audit_logs FOR INSERT TO authenticated WITH CHECK ((actor_id = (select auth.uid())));


--
-- Name: business_characteristics; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.business_characteristics ENABLE ROW LEVEL SECURITY;

--
-- Name: business_locations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.business_locations ENABLE ROW LEVEL SECURITY;

--
-- Name: business_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.business_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: business_subscription; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.business_subscription ENABLE ROW LEVEL SECURITY;

--
-- Name: campaign_results; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.campaign_results ENABLE ROW LEVEL SECURITY;

--
-- Name: campaign_share_plan; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.campaign_share_plan ENABLE ROW LEVEL SECURITY;

--
-- Name: capital_assets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.capital_assets ENABLE ROW LEVEL SECURITY;

--
-- Name: compliance_evidence; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.compliance_evidence ENABLE ROW LEVEL SECURITY;

--
-- Name: compliance_licences; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.compliance_licences ENABLE ROW LEVEL SECURITY;

--
-- Name: compliance_obligations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.compliance_obligations ENABLE ROW LEVEL SECURITY;

--
-- Name: compliance_rules; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.compliance_rules ENABLE ROW LEVEL SECURITY;

--
-- Name: customer_channels; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.customer_channels ENABLE ROW LEVEL SECURITY;

--
-- Name: customer_interactions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.customer_interactions ENABLE ROW LEVEL SECURITY;

--
-- Name: customers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;

--
-- Name: employees; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.employees ENABLE ROW LEVEL SECURITY;

--
-- Name: expense_categories; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.expense_categories ENABLE ROW LEVEL SECURITY;

--
-- Name: expenses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;

--
-- Name: finance_accounts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.finance_accounts ENABLE ROW LEVEL SECURITY;

--
-- Name: finance_audit_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.finance_audit_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: finance_payments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.finance_payments ENABLE ROW LEVEL SECURITY;

--
-- Name: finance_transfers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.finance_transfers ENABLE ROW LEVEL SECURITY;

--
-- Name: income_tax_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.income_tax_records ENABLE ROW LEVEL SECURITY;

--
-- Name: inventory_purchase_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.inventory_purchase_items ENABLE ROW LEVEL SECURITY;

--
-- Name: inventory_purchases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.inventory_purchases ENABLE ROW LEVEL SECURITY;

--
-- Name: market_audiences; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.market_audiences ENABLE ROW LEVEL SECURITY;

--
-- Name: marketing_activities; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.marketing_activities ENABLE ROW LEVEL SECURITY;

--
-- Name: marketing_campaigns; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.marketing_campaigns ENABLE ROW LEVEL SECURITY;

--
-- Name: marketing_reach; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.marketing_reach ENABLE ROW LEVEL SECURITY;

--
-- Name: market_audiences own audiences; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own audiences" ON public.market_audiences TO authenticated USING (((select auth.uid()) = user_id)) WITH CHECK (((select auth.uid()) = user_id));


--
-- Name: business_characteristics own business characteristics; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own business characteristics" ON public.business_characteristics TO authenticated USING ((business_id = (select auth.uid()))) WITH CHECK ((business_id = (select auth.uid())));


--
-- Name: campaign_results own campaign results; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own campaign results" ON public.campaign_results TO authenticated USING (((select auth.uid()) = user_id)) WITH CHECK (((select auth.uid()) = user_id));


--
-- Name: compliance_evidence own compliance evidence; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own compliance evidence" ON public.compliance_evidence TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: compliance_licences own compliance licences; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own compliance licences" ON public.compliance_licences TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: compliance_obligations own compliance obligations; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own compliance obligations" ON public.compliance_obligations TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: compliance_rules own compliance rules; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own compliance rules" ON public.compliance_rules TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: customer_interactions own customer interactions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own customer interactions" ON public.customer_interactions TO authenticated USING (((select auth.uid()) = user_id)) WITH CHECK (((select auth.uid()) = user_id));


--
-- Name: expense_categories own expense categories; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own expense categories" ON public.expense_categories TO authenticated USING (((select auth.uid()) = user_id)) WITH CHECK (((select auth.uid()) = user_id));


--
-- Name: marketing_activities own marketing activities; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own marketing activities" ON public.marketing_activities TO authenticated USING (((select auth.uid()) = user_id)) WITH CHECK (((select auth.uid()) = user_id));


--
-- Name: marketing_reach own marketing reach; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own marketing reach" ON public.marketing_reach TO authenticated USING (((select auth.uid()) = user_id)) WITH CHECK (((select auth.uid()) = user_id));


--
-- Name: profiles own profile; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own profile" ON public.profiles TO authenticated USING ((id = (select auth.uid()))) WITH CHECK ((id = (select auth.uid())));


--
-- Name: campaign_results own rows; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: campaign_share_plan own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.campaign_share_plan TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: capital_assets own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.capital_assets TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: compliance_evidence own rows; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: compliance_licences own rows; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: compliance_obligations own rows; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: compliance_rules own rows; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: customer_channels own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.customer_channels TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: customers own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.customers TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: employees own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.employees TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: expenses own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.expenses TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: finance_accounts own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.finance_accounts TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: finance_audit_logs own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.finance_audit_logs TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: finance_payments own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.finance_payments TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: finance_transfers own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.finance_transfers TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: income_tax_records own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.income_tax_records TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: inventory_purchase_items own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.inventory_purchase_items TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: inventory_purchases own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.inventory_purchases TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: market_audiences own rows; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: marketing_campaigns own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.marketing_campaigns TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: paye_records own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.paye_records TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: product_categories own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.product_categories TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: products own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.products TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: quotation_items own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.quotation_items TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: quotations own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.quotations TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sale_items own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sale_items TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sales own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sales TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sales_order_items own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sales_order_items TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sales_orders own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sales_orders TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sales_payments own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sales_payments TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sales_return_items own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sales_return_items TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: sales_returns own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.sales_returns TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: stock_movements own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.stock_movements TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: stock_transfers own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.stock_transfers TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: suppliers own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.suppliers TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: tax_documents own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.tax_documents TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: tax_expenses own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.tax_expenses TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: tax_imports own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.tax_imports TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: tax_purchases own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.tax_purchases TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: tax_sales own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.tax_sales TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: tax_settings own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.tax_settings TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: vat_returns own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.vat_returns TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: warehouses own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.warehouses TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: withholding_records own rows; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own rows" ON public.withholding_records TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: business_settings own settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own settings" ON public.business_settings TO authenticated USING ((user_id = (select auth.uid()))) WITH CHECK ((user_id = (select auth.uid())));


--
-- Name: campaign_share_plan own share plan; Type: POLICY; Schema: public; Owner: -
--




--
-- Name: business_subscription own subscription readable; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "own subscription readable" ON public.business_subscription FOR SELECT TO authenticated USING ((business_id = (select auth.uid())));


--
-- Name: paye_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.paye_records ENABLE ROW LEVEL SECURITY;

--
-- Name: permission_catalog; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.permission_catalog ENABLE ROW LEVEL SECURITY;

--
-- Name: product_categories; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.product_categories ENABLE ROW LEVEL SECURITY;

--
-- Name: products; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;

--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: quotation_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.quotation_items ENABLE ROW LEVEL SECURITY;

--
-- Name: quotations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.quotations ENABLE ROW LEVEL SECURITY;

--
-- Name: admin_audit_logs read own audit logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "read own audit logs" ON public.admin_audit_logs FOR SELECT TO authenticated USING (((actor_id = (select auth.uid())) OR public.has_role((select auth.uid()), 'admin'::public.app_role)));


--
-- Name: user_permission_overrides read own overrides; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "read own overrides" ON public.user_permission_overrides FOR SELECT TO authenticated USING (((user_id = (select auth.uid())) OR public.has_role((select auth.uid()), 'admin'::public.app_role)));


--
-- Name: user_roles read own roles; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "read own roles" ON public.user_roles FOR SELECT TO authenticated USING ((user_id = (select auth.uid())));


--
-- Name: permission_catalog read permission catalog; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "read permission catalog" ON public.permission_catalog FOR SELECT TO authenticated USING (true);


--
-- Name: role_permissions read role permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "read role permissions" ON public.role_permissions FOR SELECT TO authenticated USING (true);


--
-- Name: role_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: sale_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sale_items ENABLE ROW LEVEL SECURITY;

--
-- Name: sales; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;

--
-- Name: sales_order_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales_order_items ENABLE ROW LEVEL SECURITY;

--
-- Name: sales_orders; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales_orders ENABLE ROW LEVEL SECURITY;

--
-- Name: sales_payments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales_payments ENABLE ROW LEVEL SECURITY;

--
-- Name: sales_return_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales_return_items ENABLE ROW LEVEL SECURITY;

--
-- Name: sales_returns; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales_returns ENABLE ROW LEVEL SECURITY;

--
-- Name: stock_movements; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stock_movements ENABLE ROW LEVEL SECURITY;

--
-- Name: stock_transfers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stock_transfers ENABLE ROW LEVEL SECURITY;

--
-- Name: suppliers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.suppliers ENABLE ROW LEVEL SECURITY;

--
-- Name: tax_documents; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tax_documents ENABLE ROW LEVEL SECURITY;

--
-- Name: tax_expenses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tax_expenses ENABLE ROW LEVEL SECURITY;

--
-- Name: tax_imports; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tax_imports ENABLE ROW LEVEL SECURITY;

--
-- Name: tax_purchases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tax_purchases ENABLE ROW LEVEL SECURITY;

--
-- Name: tax_sales; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tax_sales ENABLE ROW LEVEL SECURITY;

--
-- Name: tax_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tax_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: user_permission_overrides; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_permission_overrides ENABLE ROW LEVEL SECURITY;

--
-- Name: user_roles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

--
-- Name: vat_returns; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.vat_returns ENABLE ROW LEVEL SECURITY;

--
-- Name: warehouses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.warehouses ENABLE ROW LEVEL SECURITY;

--
-- Name: withholding_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.withholding_records ENABLE ROW LEVEL SECURITY;

--
-- PostgreSQL database dump complete
--



CREATE INDEX IF NOT EXISTS restore_admin_audit_logs_actor_id_idx ON public.admin_audit_logs (actor_id);

CREATE INDEX IF NOT EXISTS restore_business_characteristics_business_id_idx ON public.business_characteristics (business_id);

CREATE INDEX IF NOT EXISTS restore_business_locations_user_id_idx ON public.business_locations (user_id);

CREATE INDEX IF NOT EXISTS restore_business_settings_user_id_idx ON public.business_settings (user_id);

CREATE INDEX IF NOT EXISTS restore_business_subscription_business_id_idx ON public.business_subscription (business_id);

CREATE INDEX IF NOT EXISTS restore_campaign_results_user_id_idx ON public.campaign_results (user_id);

CREATE INDEX IF NOT EXISTS restore_campaign_results_campaign_id_idx ON public.campaign_results (campaign_id);

CREATE INDEX IF NOT EXISTS restore_campaign_share_plan_user_id_idx ON public.campaign_share_plan (user_id);

CREATE INDEX IF NOT EXISTS restore_campaign_share_plan_campaign_id_idx ON public.campaign_share_plan (campaign_id);

CREATE INDEX IF NOT EXISTS restore_campaign_share_plan_channel_id_idx ON public.campaign_share_plan (channel_id);

CREATE INDEX IF NOT EXISTS restore_campaign_share_plan_audience_id_idx ON public.campaign_share_plan (audience_id);

CREATE INDEX IF NOT EXISTS restore_capital_assets_user_id_idx ON public.capital_assets (user_id);

CREATE INDEX IF NOT EXISTS restore_compliance_evidence_user_id_idx ON public.compliance_evidence (user_id);

CREATE INDEX IF NOT EXISTS restore_compliance_evidence_obligation_id_idx ON public.compliance_evidence (obligation_id);

CREATE INDEX IF NOT EXISTS restore_compliance_evidence_document_id_idx ON public.compliance_evidence (document_id);

CREATE INDEX IF NOT EXISTS restore_compliance_licences_user_id_idx ON public.compliance_licences (user_id);

CREATE INDEX IF NOT EXISTS restore_compliance_licences_obligation_id_idx ON public.compliance_licences (obligation_id);

CREATE INDEX IF NOT EXISTS restore_compliance_licences_document_id_idx ON public.compliance_licences (document_id);

CREATE INDEX IF NOT EXISTS restore_compliance_obligations_user_id_idx ON public.compliance_obligations (user_id);

CREATE INDEX IF NOT EXISTS restore_compliance_obligations_rule_id_idx ON public.compliance_obligations (rule_id);

CREATE INDEX IF NOT EXISTS restore_compliance_obligations_document_id_idx ON public.compliance_obligations (document_id);

CREATE INDEX IF NOT EXISTS restore_compliance_rules_user_id_idx ON public.compliance_rules (user_id);

CREATE INDEX IF NOT EXISTS restore_customer_channels_user_id_idx ON public.customer_channels (user_id);

CREATE INDEX IF NOT EXISTS restore_customer_interactions_user_id_idx ON public.customer_interactions (user_id);

CREATE INDEX IF NOT EXISTS restore_customer_interactions_customer_id_idx ON public.customer_interactions (customer_id);

CREATE INDEX IF NOT EXISTS restore_customers_user_id_idx ON public.customers (user_id);

CREATE INDEX IF NOT EXISTS restore_customers_channel_id_idx ON public.customers (channel_id);

CREATE INDEX IF NOT EXISTS restore_customers_audience_id_idx ON public.customers (audience_id);

CREATE INDEX IF NOT EXISTS restore_customers_acquired_campaign_id_idx ON public.customers (acquired_campaign_id);

CREATE INDEX IF NOT EXISTS restore_customers_assigned_to_idx ON public.customers (assigned_to);

CREATE INDEX IF NOT EXISTS restore_customers_converted_sale_id_idx ON public.customers (converted_sale_id);

CREATE INDEX IF NOT EXISTS restore_employees_user_id_idx ON public.employees (user_id);

CREATE INDEX IF NOT EXISTS restore_expense_categories_user_id_idx ON public.expense_categories (user_id);

CREATE INDEX IF NOT EXISTS restore_expenses_user_id_idx ON public.expenses (user_id);

CREATE INDEX IF NOT EXISTS restore_finance_accounts_user_id_idx ON public.finance_accounts (user_id);

CREATE INDEX IF NOT EXISTS restore_finance_audit_logs_user_id_idx ON public.finance_audit_logs (user_id);

CREATE INDEX IF NOT EXISTS restore_finance_audit_logs_entity_id_idx ON public.finance_audit_logs (entity_id);

CREATE INDEX IF NOT EXISTS restore_finance_payments_user_id_idx ON public.finance_payments (user_id);

CREATE INDEX IF NOT EXISTS restore_finance_payments_account_id_idx ON public.finance_payments (account_id);

CREATE INDEX IF NOT EXISTS restore_finance_payments_customer_id_idx ON public.finance_payments (customer_id);

CREATE INDEX IF NOT EXISTS restore_finance_payments_supplier_id_idx ON public.finance_payments (supplier_id);

CREATE INDEX IF NOT EXISTS restore_finance_transfers_user_id_idx ON public.finance_transfers (user_id);

CREATE INDEX IF NOT EXISTS restore_finance_transfers_from_account_id_idx ON public.finance_transfers (from_account_id);

CREATE INDEX IF NOT EXISTS restore_finance_transfers_to_account_id_idx ON public.finance_transfers (to_account_id);

CREATE INDEX IF NOT EXISTS restore_income_tax_records_user_id_idx ON public.income_tax_records (user_id);

CREATE INDEX IF NOT EXISTS restore_inventory_purchase_items_user_id_idx ON public.inventory_purchase_items (user_id);

CREATE INDEX IF NOT EXISTS restore_inventory_purchase_items_purchase_id_idx ON public.inventory_purchase_items (purchase_id);

CREATE INDEX IF NOT EXISTS restore_inventory_purchase_items_product_id_idx ON public.inventory_purchase_items (product_id);

CREATE INDEX IF NOT EXISTS restore_inventory_purchases_user_id_idx ON public.inventory_purchases (user_id);

CREATE INDEX IF NOT EXISTS restore_inventory_purchases_supplier_id_idx ON public.inventory_purchases (supplier_id);

CREATE INDEX IF NOT EXISTS restore_inventory_purchases_warehouse_id_idx ON public.inventory_purchases (warehouse_id);

CREATE INDEX IF NOT EXISTS restore_market_audiences_user_id_idx ON public.market_audiences (user_id);

CREATE INDEX IF NOT EXISTS restore_marketing_activities_user_id_idx ON public.marketing_activities (user_id);

CREATE INDEX IF NOT EXISTS restore_marketing_activities_campaign_id_idx ON public.marketing_activities (campaign_id);

CREATE INDEX IF NOT EXISTS restore_marketing_activities_expense_id_idx ON public.marketing_activities (expense_id);

CREATE INDEX IF NOT EXISTS restore_marketing_campaigns_user_id_idx ON public.marketing_campaigns (user_id);

CREATE INDEX IF NOT EXISTS restore_marketing_campaigns_audience_id_idx ON public.marketing_campaigns (audience_id);

CREATE INDEX IF NOT EXISTS restore_marketing_reach_user_id_idx ON public.marketing_reach (user_id);

CREATE INDEX IF NOT EXISTS restore_marketing_reach_channel_id_idx ON public.marketing_reach (channel_id);

CREATE INDEX IF NOT EXISTS restore_marketing_reach_campaign_id_idx ON public.marketing_reach (campaign_id);

CREATE INDEX IF NOT EXISTS restore_paye_records_user_id_idx ON public.paye_records (user_id);

CREATE INDEX IF NOT EXISTS restore_product_categories_user_id_idx ON public.product_categories (user_id);

CREATE INDEX IF NOT EXISTS restore_products_user_id_idx ON public.products (user_id);

CREATE INDEX IF NOT EXISTS restore_products_category_id_idx ON public.products (category_id);

CREATE INDEX IF NOT EXISTS restore_products_supplier_id_idx ON public.products (supplier_id);

CREATE INDEX IF NOT EXISTS restore_products_warehouse_id_idx ON public.products (warehouse_id);

CREATE INDEX IF NOT EXISTS restore_quotation_items_user_id_idx ON public.quotation_items (user_id);

CREATE INDEX IF NOT EXISTS restore_quotation_items_quotation_id_idx ON public.quotation_items (quotation_id);

CREATE INDEX IF NOT EXISTS restore_quotation_items_product_id_idx ON public.quotation_items (product_id);

CREATE INDEX IF NOT EXISTS restore_quotations_user_id_idx ON public.quotations (user_id);

CREATE INDEX IF NOT EXISTS restore_quotations_customer_id_idx ON public.quotations (customer_id);

CREATE INDEX IF NOT EXISTS restore_sale_items_user_id_idx ON public.sale_items (user_id);

CREATE INDEX IF NOT EXISTS restore_sale_items_sale_id_idx ON public.sale_items (sale_id);

CREATE INDEX IF NOT EXISTS restore_sale_items_product_id_idx ON public.sale_items (product_id);

CREATE INDEX IF NOT EXISTS restore_sales_user_id_idx ON public.sales (user_id);

CREATE INDEX IF NOT EXISTS restore_sales_customer_id_idx ON public.sales (customer_id);

CREATE INDEX IF NOT EXISTS restore_sales_order_items_user_id_idx ON public.sales_order_items (user_id);

CREATE INDEX IF NOT EXISTS restore_sales_order_items_order_id_idx ON public.sales_order_items (order_id);

CREATE INDEX IF NOT EXISTS restore_sales_order_items_product_id_idx ON public.sales_order_items (product_id);

CREATE INDEX IF NOT EXISTS restore_sales_orders_user_id_idx ON public.sales_orders (user_id);

CREATE INDEX IF NOT EXISTS restore_sales_orders_customer_id_idx ON public.sales_orders (customer_id);

CREATE INDEX IF NOT EXISTS restore_sales_payments_user_id_idx ON public.sales_payments (user_id);

CREATE INDEX IF NOT EXISTS restore_sales_payments_sale_id_idx ON public.sales_payments (sale_id);

CREATE INDEX IF NOT EXISTS restore_sales_return_items_user_id_idx ON public.sales_return_items (user_id);

CREATE INDEX IF NOT EXISTS restore_sales_return_items_return_id_idx ON public.sales_return_items (return_id);

CREATE INDEX IF NOT EXISTS restore_sales_return_items_product_id_idx ON public.sales_return_items (product_id);

CREATE INDEX IF NOT EXISTS restore_sales_returns_user_id_idx ON public.sales_returns (user_id);

CREATE INDEX IF NOT EXISTS restore_sales_returns_sale_id_idx ON public.sales_returns (sale_id);

CREATE INDEX IF NOT EXISTS restore_stock_movements_user_id_idx ON public.stock_movements (user_id);

CREATE INDEX IF NOT EXISTS restore_stock_movements_product_id_idx ON public.stock_movements (product_id);

CREATE INDEX IF NOT EXISTS restore_stock_transfers_user_id_idx ON public.stock_transfers (user_id);

CREATE INDEX IF NOT EXISTS restore_stock_transfers_product_id_idx ON public.stock_transfers (product_id);

CREATE INDEX IF NOT EXISTS restore_stock_transfers_from_warehouse_id_idx ON public.stock_transfers (from_warehouse_id);

CREATE INDEX IF NOT EXISTS restore_stock_transfers_to_warehouse_id_idx ON public.stock_transfers (to_warehouse_id);

CREATE INDEX IF NOT EXISTS restore_suppliers_user_id_idx ON public.suppliers (user_id);

CREATE INDEX IF NOT EXISTS restore_tax_documents_user_id_idx ON public.tax_documents (user_id);

CREATE INDEX IF NOT EXISTS restore_tax_documents_sale_id_idx ON public.tax_documents (sale_id);

CREATE INDEX IF NOT EXISTS restore_tax_expenses_user_id_idx ON public.tax_expenses (user_id);

CREATE INDEX IF NOT EXISTS restore_tax_expenses_supplier_id_idx ON public.tax_expenses (supplier_id);

CREATE INDEX IF NOT EXISTS restore_tax_expenses_campaign_id_idx ON public.tax_expenses (campaign_id);

CREATE INDEX IF NOT EXISTS restore_tax_expenses_recurring_parent_id_idx ON public.tax_expenses (recurring_parent_id);

CREATE INDEX IF NOT EXISTS restore_tax_imports_user_id_idx ON public.tax_imports (user_id);

CREATE INDEX IF NOT EXISTS restore_tax_purchases_user_id_idx ON public.tax_purchases (user_id);

CREATE INDEX IF NOT EXISTS restore_tax_sales_user_id_idx ON public.tax_sales (user_id);

CREATE INDEX IF NOT EXISTS restore_tax_settings_user_id_idx ON public.tax_settings (user_id);

CREATE INDEX IF NOT EXISTS restore_user_permission_overrides_user_id_idx ON public.user_permission_overrides (user_id);

CREATE INDEX IF NOT EXISTS restore_user_roles_user_id_idx ON public.user_roles (user_id);

CREATE INDEX IF NOT EXISTS restore_vat_returns_user_id_idx ON public.vat_returns (user_id);

CREATE INDEX IF NOT EXISTS restore_warehouses_user_id_idx ON public.warehouses (user_id);

CREATE INDEX IF NOT EXISTS restore_withholding_records_user_id_idx ON public.withholding_records (user_id);

CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();
REVOKE EXECUTE ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.has_role(uuid, public.app_role), public.has_permission(uuid, text), public.has_capability(uuid, text), public.owner_alert_metrics(date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role), public.has_permission(uuid, text), public.has_capability(uuid, text), public.owner_alert_metrics(date, integer, integer) TO authenticated, service_role;
SET check_function_bodies = true;

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('sales.view', 'Sales', 'View', 'View sales records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('sales.create', 'Sales', 'Create', 'Create sales records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('sales.update', 'Sales', 'Update', 'Edit sales records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('sales.delete', 'Sales', 'Delete', 'Delete sales records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('sales.export', 'Sales', 'Export', 'Export sales data', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('reports.view', 'Reports', 'View', 'View reports', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('reports.export', 'Reports', 'Export', 'Export reports', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('inventory.view', 'Inventory', 'View', 'View inventory', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('inventory.update', 'Inventory', 'Update', 'Update inventory', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('customers.view', 'Customers', 'View', 'View customers', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('customers.update', 'Customers', 'Update', 'Edit customers', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('finance.view', 'Finance', 'View', 'View finance records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('finance.update', 'Finance', 'Update', 'Edit finance records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('compliance.view', 'Compliance', 'View', 'View compliance and tax records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('compliance.update', 'Compliance', 'Update', 'Edit compliance and tax records', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('employees.view', 'Employees', 'View', 'View employees', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('employees.update', 'Employees', 'Update', 'Edit employees', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.permission_catalog (permission_key, module, action, description, active, created_at) VALUES ('administration.manage', 'Administration', 'Manage', 'Manage administration settings and access', 't', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('2858bf72-b47a-4577-894c-156f955a92c7', 'admin', 'sales.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('48ce24a5-6b28-4991-aaf6-18b14f73ae57', 'admin', 'sales.create', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('9e16a8d9-b5f8-4b1e-8d20-5af192b750c7', 'admin', 'sales.update', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('6789cfa6-cb86-4e7f-9f25-e6066b41f266', 'admin', 'sales.delete', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('a5ec42b1-cad4-43dd-8a73-d9fc463a40b7', 'admin', 'sales.export', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('99226ce1-88a2-4d98-be19-ada4017787c8', 'admin', 'reports.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('379e76d6-e1cf-4bb6-b87c-686bf6a9466f', 'admin', 'reports.export', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('b297d3c3-731c-4873-ab0e-e0a087097630', 'admin', 'inventory.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('0295a291-2e08-498e-ab44-573f39d9a8dc', 'admin', 'inventory.update', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('4683cc1e-297f-411b-a1d4-92d6d3086353', 'admin', 'customers.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('f8c6d50a-9fa1-452d-95c9-72477478cb69', 'admin', 'customers.update', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('fb03478b-1fb7-4533-8f64-a491039e6331', 'admin', 'finance.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('372cf7ae-bb3a-477e-b23a-b7cacb0cdd76', 'admin', 'finance.update', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('0929b346-e6a8-4e2b-8db3-c88eceb17107', 'admin', 'compliance.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('baa9ebd7-7903-44c3-aee7-b39b6fbfce43', 'admin', 'compliance.update', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('11718557-5f58-474f-bc8c-58cdc3e02f1c', 'admin', 'employees.view', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('21a8bad5-6768-4cf5-8ec2-d46684605983', 'admin', 'employees.update', 'ALL', '2026-08-31 10:53:54.761724+00');

INSERT INTO public.role_permissions (id, role, permission_key, scope, created_at) VALUES ('6ace7f25-8505-4227-a37a-f022bc2134b7', 'admin', 'administration.manage', 'ALL', '2026-08-31 10:53:54.761724+00');
