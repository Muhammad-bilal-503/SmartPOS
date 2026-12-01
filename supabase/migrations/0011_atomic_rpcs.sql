-- 0011_atomic_rpcs.sql
-- SmartPOS v1: Hardened SECURITY DEFINER transactional RPCs.

-- Internal helper: atomic sequential document numbering
CREATE OR REPLACE FUNCTION app.next_document_number(
  p_business_id UUID,
  p_branch_id UUID,
  p_doc_type TEXT,
  p_prefix TEXT DEFAULT ''
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_next BIGINT;
  v_pfx TEXT;
BEGIN
  INSERT INTO public.document_sequences (business_id, branch_id, doc_type, prefix, last_number)
  VALUES (p_business_id, p_branch_id, p_doc_type, p_prefix, 1)
  ON CONFLICT (business_id, branch_id, doc_type)
  DO UPDATE SET last_number = public.document_sequences.last_number + 1, updated_at = now()
  RETURNING last_number, prefix INTO v_next, v_pfx;

  RETURN COALESCE(NULLIF(v_pfx, ''), '') || lpad(v_next::text, 6, '0');
END;
$$;

-- 1. register_business
CREATE OR REPLACE FUNCTION public.register_business(
  p_name TEXT,
  p_business_type TEXT,
  p_phone TEXT DEFAULT NULL,
  p_email TEXT DEFAULT NULL,
  p_city TEXT DEFAULT NULL,
  p_address TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_business_id UUID;
  v_branch_id UUID;
  v_warehouse_id UUID;
  v_plan_id UUID;
  v_member_id UUID;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthenticated';
  END IF;

  INSERT INTO public.businesses (name, business_type, owner_user_id, phone, email, city, address)
  VALUES (trim(p_name), p_business_type, v_uid, p_phone, p_email, p_city, p_address)
  RETURNING id INTO v_business_id;

  INSERT INTO public.business_settings (business_id) VALUES (v_business_id);

  INSERT INTO public.branches (business_id, code, name, phone, city, address, is_default)
  VALUES (v_business_id, 'MAIN', 'Main Branch', p_phone, p_city, p_address, true)
  RETURNING id INTO v_branch_id;

  INSERT INTO public.warehouses (business_id, branch_id, code, name, is_default)
  VALUES (v_business_id, v_branch_id, 'MAIN-WH', 'Main Warehouse', true)
  RETURNING id INTO v_warehouse_id;

  INSERT INTO public.cash_registers (business_id, branch_id, code, name)
  VALUES (v_business_id, v_branch_id, 'REG-01', 'Counter 1');

  INSERT INTO public.business_members (business_id, user_id, role_code, all_branches_access, default_branch_id, status)
  VALUES (v_business_id, v_uid, 'owner', true, v_branch_id, 'active')
  RETURNING id INTO v_member_id;

  INSERT INTO public.payment_methods (business_id, code, name, is_cash) VALUES
    (v_business_id, 'cash', 'Cash', true),
    (v_business_id, 'jazzcash', 'JazzCash', false),
    (v_business_id, 'easypaisa', 'EasyPaisa', false),
    (v_business_id, 'bank_transfer', 'Bank Transfer', false),
    (v_business_id, 'card', 'Card', false),
    (v_business_id, 'store_credit', 'Store Credit', false);

  INSERT INTO public.expense_categories (business_id, name) VALUES
    (v_business_id, 'Rent'),
    (v_business_id, 'Electricity & Utilities'),
    (v_business_id, 'Staff Salaries'),
    (v_business_id, 'Delivery & Transport'),
    (v_business_id, 'Miscellaneous');

  SELECT id INTO v_plan_id FROM public.subscription_plans WHERE code = 'starter_monthly' LIMIT 1;
  IF v_plan_id IS NULL THEN
    RAISE EXCEPTION 'Default subscription plan starter_monthly not found';
  END IF;

  INSERT INTO public.subscriptions (business_id, plan_id, status, current_period_start, current_period_end, trial_ends_at)
  VALUES (v_business_id, v_plan_id, 'trialing', now(), now() + interval '14 days', now() + interval '14 days');

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (v_business_id, v_branch_id, v_uid, 'business.registered', 'business', v_business_id, jsonb_build_object('name', p_name, 'type', p_business_type));

  RETURN v_business_id;
END;
$$;

-- 2. transfer_business_ownership
CREATE OR REPLACE FUNCTION public.transfer_business_ownership(
  p_business_id UUID,
  p_new_owner_user_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.is_business_owner(p_business_id) THEN
    RAISE EXCEPTION 'Only the current owner can transfer ownership';
  END IF;
  IF p_new_owner_user_id = v_uid THEN
    RAISE EXCEPTION 'Target user is already the owner';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.business_members
    WHERE business_id = p_business_id AND user_id = p_new_owner_user_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'Target user must be an active member of the business';
  END IF;

  PERFORM set_config('app.allow_owner_transfer', 'true', true);

  UPDATE public.business_members SET role_code = 'manager'
  WHERE business_id = p_business_id AND user_id = v_uid;

  UPDATE public.business_members SET role_code = 'owner', all_branches_access = true
  WHERE business_id = p_business_id AND user_id = p_new_owner_user_id;

  UPDATE public.businesses SET owner_user_id = p_new_owner_user_id
  WHERE id = p_business_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, old_data, new_data)
  VALUES (p_business_id, NULL, v_uid, 'business.ownership_transferred', 'business', p_business_id,
    jsonb_build_object('owner_user_id', v_uid), jsonb_build_object('owner_user_id', p_new_owner_user_id));
END;
$$;

-- 3. open_register_shift_atomic
CREATE OR REPLACE FUNCTION public.open_register_shift_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_register_id UUID,
  p_opening_float NUMERIC(14,2) DEFAULT 0.00,
  p_notes TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_shift_id UUID;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'register.open_close') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);

  IF p_opening_float < 0 THEN RAISE EXCEPTION 'opening_float cannot be negative'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.cash_registers
    WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_register_id AND is_active = true
  ) THEN
    RAISE EXCEPTION 'Active cash register not found in branch';
  END IF;

  INSERT INTO public.register_shifts (business_id, branch_id, register_id, opened_by, opening_float, notes)
  VALUES (p_business_id, p_branch_id, p_register_id, v_uid, p_opening_float, p_notes)
  RETURNING id INTO v_shift_id;

  IF p_opening_float > 0 THEN
    INSERT INTO public.cash_movements (business_id, branch_id, shift_id, movement_type, amount_delta, balance_after, reference_type, reference_id, notes, created_by)
    VALUES (p_business_id, p_branch_id, v_shift_id, 'opening_float', p_opening_float, p_opening_float, 'register_shift', v_shift_id, p_notes, v_uid);
  END IF;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, p_branch_id, v_uid, 'register_shift.opened', 'register_shift', v_shift_id, jsonb_build_object('opening_float', p_opening_float));

  RETURN v_shift_id;
END;
$$;

-- 4. record_cash_movement_atomic
CREATE OR REPLACE FUNCTION public.record_cash_movement_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_shift_id UUID,
  p_movement_type TEXT,
  p_amount NUMERIC(14,2),
  p_notes TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_delta NUMERIC(14,2);
  v_cur_bal NUMERIC(14,2);
  v_mov_id UUID;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'register.cash_movement') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  IF p_movement_type NOT IN ('cash_in', 'cash_out') THEN
    RAISE EXCEPTION 'Only cash_in or cash_out are permitted via this RPC';
  END IF;
  IF p_amount <= 0 THEN RAISE EXCEPTION 'Amount must be positive'; END IF;

  PERFORM 1 FROM public.register_shifts
  WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_shift_id AND status = 'open'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Open register shift not found'; END IF;

  SELECT COALESCE(SUM(amount_delta), 0.00) INTO v_cur_bal
  FROM public.cash_movements
  WHERE business_id = p_business_id AND shift_id = p_shift_id;

  v_delta := CASE WHEN p_movement_type = 'cash_in' THEN p_amount ELSE -p_amount END;
  IF v_cur_bal + v_delta < 0 THEN
    RAISE EXCEPTION 'Insufficient cash in drawer for cash_out';
  END IF;

  INSERT INTO public.cash_movements (business_id, branch_id, shift_id, movement_type, amount_delta, balance_after, notes, created_by)
  VALUES (p_business_id, p_branch_id, p_shift_id, p_movement_type, v_delta, v_cur_bal + v_delta, p_notes, v_uid)
  RETURNING id INTO v_mov_id;

  RETURN v_mov_id;
END;
$$;

-- 5. close_register_shift_atomic (permitted even if subscription expired)
CREATE OR REPLACE FUNCTION public.close_register_shift_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_shift_id UUID,
  p_actual_closing_cash NUMERIC(14,2),
  p_notes TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_expected NUMERIC(14,2);
  v_diff NUMERIC(14,2);
  v_z_num TEXT;
  v_z_data JSONB;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'register.open_close') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  IF p_actual_closing_cash < 0 THEN RAISE EXCEPTION 'actual_closing_cash cannot be negative'; END IF;

  PERFORM 1 FROM public.register_shifts
  WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_shift_id AND status = 'open'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Open register shift not found'; END IF;

  SELECT COALESCE(SUM(amount_delta), 0.00) INTO v_expected
  FROM public.cash_movements
  WHERE business_id = p_business_id AND shift_id = p_shift_id;

  v_diff := p_actual_closing_cash - v_expected;
  v_z_num := app.next_document_number(p_business_id, p_branch_id, 'z_report', 'Z-');

  SELECT jsonb_build_object(
    'z_report_number', v_z_num,
    'expected_closing_cash', v_expected,
    'actual_closing_cash', p_actual_closing_cash,
    'cash_difference', v_diff,
    'sales_count', (SELECT COUNT(*) FROM public.sales s WHERE s.business_id = p_business_id AND s.register_shift_id = p_shift_id AND s.status = 'completed'),
    'gross_sales', (SELECT COALESCE(SUM(total_amount), 0) FROM public.sales s WHERE s.business_id = p_business_id AND s.register_shift_id = p_shift_id AND s.status = 'completed'),
    'total_refunds', (SELECT COALESCE(SUM(total_refund), 0) FROM public.sales_returns sr WHERE sr.business_id = p_business_id AND sr.register_shift_id = p_shift_id),
    'payments_by_method', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('method', pm.name, 'is_cash', pm.is_cash, 'direction', p.direction, 'total', sub.tot)), '[]'::jsonb)
      FROM (
        SELECT payment_method_id, direction, SUM(amount) AS tot
        FROM public.payments
        WHERE business_id = p_business_id AND register_shift_id = p_shift_id
        GROUP BY payment_method_id, direction
      ) sub
      JOIN public.payment_methods pm ON pm.id = sub.payment_method_id
      CROSS JOIN LATERAL (SELECT sub.direction) p
    )
  ) INTO v_z_data;

  UPDATE public.register_shifts
  SET status = 'closed',
      closed_by = v_uid,
      closed_at = now(),
      expected_closing_cash = v_expected,
      actual_closing_cash = p_actual_closing_cash,
      cash_difference = v_diff,
      z_report_number = v_z_num,
      z_report_data = v_z_data,
      notes = COALESCE(p_notes, notes)
  WHERE id = p_shift_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, p_branch_id, v_uid, 'register_shift.closed', 'register_shift', p_shift_id, v_z_data);

  RETURN v_z_data;
END;
$$;

-- 6. create_sale_atomic (UOM conversion, FEFO batch allocation, split/credit payments, idempotency)
CREATE OR REPLACE FUNCTION public.create_sale_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_warehouse_id UUID,
  p_register_shift_id UUID,
  p_customer_id UUID,
  p_items JSONB,
  p_payments JSONB,
  p_discount_amount NUMERIC(14,2) DEFAULT 0.00,
  p_idempotency_key UUID DEFAULT gen_random_uuid(),
  p_notes TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_existing_id UUID;
  v_sale_id UUID;
  v_invoice_no TEXT;
  v_allow_neg BOOLEAN;
  v_fbr_enabled BOOLEAN;
  v_subtotal NUMERIC(14,2) := 0.00;
  v_tax_total NUMERIC(14,2) := 0.00;
  v_total NUMERIC(14,2) := 0.00;
  v_paid_total NUMERIC(14,2) := 0.00;
  v_due NUMERIC(14,2) := 0.00;
  v_pay_status payment_status;
  v_item JSONB;
  v_pay JSONB;
  v_var RECORD;
  v_uom RECORD;
  v_conv NUMERIC(14,4);
  v_uom_name TEXT;
  v_qty NUMERIC(14,3);
  v_base_qty NUMERIC(14,3);
  v_unit_price NUMERIC(14,2);
  v_line_disc NUMERIC(14,2);
  v_line_tax NUMERIC(14,2);
  v_line_total NUMERIC(14,2);
  v_sale_item_id UUID;
  v_cur_stock NUMERIC(14,3);
  v_rem_qty NUMERIC(14,3);
  v_batch RECORD;
  v_take_qty NUMERIC(14,3);
  v_pm RECORD;
  v_drawer_bal NUMERIC(14,2);
  v_cust RECORD;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'sales.create') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);

  -- Idempotency check
  SELECT id INTO v_existing_id FROM public.sales
  WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
  IF v_existing_id IS NOT NULL THEN
    RETURN v_existing_id;
  END IF;

  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Sale must contain at least one item';
  END IF;

  IF p_discount_amount > 0 AND NOT app.has_permission(p_business_id, 'sales.discount_override') THEN
    RAISE EXCEPTION 'Permission denied for manual discount override';
  END IF;

  IF p_register_shift_id IS NOT NULL THEN
    PERFORM 1 FROM public.register_shifts
    WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_register_shift_id AND status = 'open'
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Open register shift not found for branch'; END IF;
  END IF;

  SELECT allow_negative_stock INTO v_allow_neg FROM public.business_settings WHERE business_id = p_business_id;
  SELECT EXISTS (
    SELECT 1 FROM public.fbr_integration_settings
    WHERE business_id = p_business_id AND is_enabled = true AND (branch_id = p_branch_id OR branch_id IS NULL)
  ) INTO v_fbr_enabled;

  v_invoice_no := app.next_document_number(p_business_id, p_branch_id, 'invoice', 'INV-');

  INSERT INTO public.sales (
    business_id, branch_id, warehouse_id, register_shift_id, customer_id, cashier_id,
    invoice_number, idempotency_key, subtotal, discount_amount, tax_amount, total_amount,
    amount_paid, payment_status, fbr_sync_status, notes
  ) VALUES (
    p_business_id, p_branch_id, p_warehouse_id, p_register_shift_id, p_customer_id, v_uid,
    v_invoice_no, p_idempotency_key, 0, p_discount_amount, 0, 0,
    0, 'unpaid', CASE WHEN v_fbr_enabled THEN 'pending' ELSE 'not_applicable' END, p_notes
  ) RETURNING id INTO v_sale_id;

  -- Process items in deterministic variant_id order to avoid deadlocks
  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_items) AS value
    ORDER BY (value ->> 'variant_id')::UUID ASC
  LOOP
    SELECT pv.*, p.name AS prod_name, p.base_unit, p.tax_rate, p.track_inventory, p.track_batches
    INTO v_var
    FROM public.product_variants pv
    JOIN public.products p ON p.business_id = pv.business_id AND p.id = pv.product_id
    WHERE pv.business_id = p_business_id AND pv.id = (v_item ->> 'variant_id')::UUID AND pv.is_active = true;
    IF NOT FOUND THEN RAISE EXCEPTION 'Variant % not found', v_item ->> 'variant_id'; END IF;

    v_qty := (v_item ->> 'quantity')::NUMERIC(14,3);
    IF v_qty <= 0 THEN RAISE EXCEPTION 'Item quantity must be positive'; END IF;

    IF v_item ? 'uom_id' AND NULLIF(v_item ->> 'uom_id', '') IS NOT NULL THEN
      SELECT * INTO v_uom FROM public.variant_uoms
      WHERE business_id = p_business_id AND variant_id = v_var.id AND id = (v_item ->> 'uom_id')::UUID AND is_active = true;
      IF NOT FOUND THEN RAISE EXCEPTION 'UOM not found for variant %', v_var.id; END IF;
      v_conv := v_uom.conversion_to_base;
      v_uom_name := v_uom.unit_name;
      v_unit_price := COALESCE(v_uom.selling_price, ROUND(v_var.selling_price * v_conv, 2));
    ELSE
      v_conv := 1.0000;
      v_uom_name := v_var.base_unit;
      v_unit_price := v_var.selling_price;
    END IF;

    v_base_qty := ROUND(v_qty * v_conv, 3);
    v_line_disc := COALESCE((v_item ->> 'discount_amount')::NUMERIC(14,2), 0.00);
    IF v_line_disc > 0 AND NOT app.has_permission(p_business_id, 'sales.discount_override') THEN
      RAISE EXCEPTION 'Permission denied for line discount override';
    END IF;

    v_line_tax := ROUND(GREATEST((v_qty * v_unit_price) - v_line_disc, 0) * (v_var.tax_rate / 100.0), 2);
    v_line_total := GREATEST((v_qty * v_unit_price) - v_line_disc, 0) + v_line_tax;

    v_subtotal := v_subtotal + ROUND(v_qty * v_unit_price, 2);
    v_tax_total := v_tax_total + v_line_tax;

    INSERT INTO public.sale_items (
      business_id, branch_id, sale_id, variant_id, uom_id, uom_name, conversion_factor,
      product_name, variant_name, sku, quantity, base_quantity, unit_price, unit_cost,
      discount_amount, tax_amount, line_total
    ) VALUES (
      p_business_id, p_branch_id, v_sale_id, v_var.id, NULLIF(v_item ->> 'uom_id', '')::UUID, v_uom_name, v_conv,
      v_var.prod_name, v_var.name, v_var.sku, v_qty, v_base_qty, v_unit_price, v_var.cost_price,
      v_line_disc, v_line_tax, v_line_total
    ) RETURNING id INTO v_sale_item_id;

    IF v_var.track_inventory THEN
      INSERT INTO public.inventory_balances (business_id, warehouse_id, variant_id, quantity_on_hand)
      VALUES (p_business_id, p_warehouse_id, v_var.id, 0)
      ON CONFLICT (business_id, warehouse_id, variant_id) DO NOTHING;

      SELECT quantity_on_hand INTO v_cur_stock
      FROM public.inventory_balances
      WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_var.id
      FOR UPDATE;

      IF NOT v_allow_neg AND v_cur_stock < v_base_qty THEN
        RAISE EXCEPTION 'Insufficient stock for SKU % (available: %, required: %)', v_var.sku, v_cur_stock, v_base_qty;
      END IF;

      IF v_var.track_batches THEN
        v_rem_qty := v_base_qty;
        FOR v_batch IN
          SELECT * FROM public.inventory_batches
          WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_var.id
            AND status = 'active' AND available_quantity > 0
          ORDER BY expiry_date ASC NULLS LAST, created_at ASC, id ASC
          FOR UPDATE
        LOOP
          EXIT WHEN v_rem_qty <= 0;
          v_take_qty := LEAST(v_rem_qty, v_batch.available_quantity);

          UPDATE public.inventory_batches
          SET available_quantity = available_quantity - v_take_qty,
              status = CASE WHEN available_quantity - v_take_qty = 0 THEN 'depleted' ELSE 'active' END
          WHERE id = v_batch.id;

          INSERT INTO public.sale_item_batch_allocations (business_id, sale_item_id, batch_id, base_quantity, unit_cost)
          VALUES (p_business_id, v_sale_item_id, v_batch.id, v_take_qty, v_batch.purchase_cost);

          v_cur_stock := v_cur_stock - v_take_qty;
          INSERT INTO public.stock_movements (
            business_id, warehouse_id, variant_id, batch_id, uom_id, movement_type,
            transaction_quantity, base_quantity_delta, balance_after, unit_cost, sale_id, created_by
          ) VALUES (
            p_business_id, p_warehouse_id, v_var.id, v_batch.id, NULLIF(v_item ->> 'uom_id', '')::UUID, 'sale',
            v_qty, -v_take_qty, v_cur_stock, v_batch.purchase_cost, v_sale_id, v_uid
          );

          v_rem_qty := v_rem_qty - v_take_qty;
        END LOOP;

        IF v_rem_qty > 0 THEN
          RAISE EXCEPTION 'Insufficient active batch stock for SKU % (short by %)', v_var.sku, v_rem_qty;
        END IF;

        UPDATE public.inventory_balances
        SET quantity_on_hand = v_cur_stock
        WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_var.id;
      ELSE
        UPDATE public.inventory_balances
        SET quantity_on_hand = quantity_on_hand - v_base_qty
        WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_var.id
        RETURNING quantity_on_hand INTO v_cur_stock;

        INSERT INTO public.stock_movements (
          business_id, warehouse_id, variant_id, uom_id, movement_type,
          transaction_quantity, base_quantity_delta, balance_after, unit_cost, sale_id, created_by
        ) VALUES (
          p_business_id, p_warehouse_id, v_var.id, NULLIF(v_item ->> 'uom_id', '')::UUID, 'sale',
          v_qty, -v_base_qty, v_cur_stock, v_var.cost_price, v_sale_id, v_uid
        );
      END IF;
    END IF;
  END LOOP;

  v_total := GREATEST(v_subtotal - p_discount_amount + v_tax_total, 0);

  -- Process split/partial payments
  IF p_payments IS NOT NULL AND jsonb_array_length(p_payments) > 0 THEN
    FOR v_pay IN SELECT value FROM jsonb_array_elements(p_payments) AS value
    LOOP
      SELECT * INTO v_pm FROM public.payment_methods
      WHERE business_id = p_business_id AND id = (v_pay ->> 'payment_method_id')::UUID AND is_active = true;
      IF NOT FOUND THEN RAISE EXCEPTION 'Payment method not found'; END IF;

      INSERT INTO public.payments (
        business_id, branch_id, payment_method_id, register_shift_id, direction, sale_id, customer_id,
        amount, reference_number, idempotency_key, received_by
      ) VALUES (
        p_business_id, p_branch_id, v_pm.id, p_register_shift_id, 'inbound', v_sale_id, p_customer_id,
        (v_pay ->> 'amount')::NUMERIC(14,2), v_pay ->> 'reference_number',
        COALESCE(NULLIF(v_pay ->> 'idempotency_key', '')::UUID, gen_random_uuid()), v_uid
      );

      v_paid_total := v_paid_total + (v_pay ->> 'amount')::NUMERIC(14,2);

      IF v_pm.is_cash AND p_register_shift_id IS NOT NULL THEN
        SELECT COALESCE(SUM(amount_delta), 0.00) INTO v_drawer_bal
        FROM public.cash_movements WHERE business_id = p_business_id AND shift_id = p_register_shift_id;

        INSERT INTO public.cash_movements (
          business_id, branch_id, shift_id, movement_type, amount_delta, balance_after, reference_type, reference_id, created_by
        ) VALUES (
          p_business_id, p_branch_id, p_register_shift_id, 'cash_sale',
          (v_pay ->> 'amount')::NUMERIC(14,2), v_drawer_bal + (v_pay ->> 'amount')::NUMERIC(14,2),
          'sale', v_sale_id, v_uid
        );
      END IF;
    END LOOP;
  END IF;

  v_due := GREATEST(v_total - v_paid_total, 0);
  v_pay_status := CASE
    WHEN v_paid_total = 0 AND v_total > 0 THEN 'unpaid'::payment_status
    WHEN v_paid_total < v_total THEN 'partial'::payment_status
    WHEN v_paid_total = v_total THEN 'paid'::payment_status
    ELSE 'overpaid'::payment_status
  END;

  IF v_due > 0 THEN
    IF p_customer_id IS NULL THEN
      RAISE EXCEPTION 'Credit sale requires a registered customer (walk-in cannot have unpaid balance)';
    END IF;
    SELECT * INTO v_cust FROM public.customers
    WHERE business_id = p_business_id AND id = p_customer_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
    IF v_cust.credit_limit > 0 AND (v_cust.current_balance + v_due) > v_cust.credit_limit THEN
      RAISE EXCEPTION 'Customer credit limit exceeded';
    END IF;

    PERFORM set_config('app.allow_balance_mutation', 'true', true);
    UPDATE public.customers SET current_balance = current_balance + v_due WHERE id = p_customer_id;

    INSERT INTO public.customer_ledger_entries (
      business_id, customer_id, entry_type, amount_delta, balance_after, reference_type, reference_id, created_by
    ) VALUES (
      p_business_id, p_customer_id, 'credit_sale', v_due, v_cust.current_balance + v_due, 'sale', v_sale_id, v_uid
    );
  END IF;

  UPDATE public.sales
  SET subtotal = v_subtotal, tax_amount = v_tax_total, total_amount = v_total,
      amount_paid = v_paid_total, payment_status = v_pay_status
  WHERE id = v_sale_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, p_branch_id, v_uid, 'sale.created', 'sale', v_sale_id,
    jsonb_build_object('invoice_number', v_invoice_no, 'total_amount', v_total, 'amount_paid', v_paid_total));

  RETURN v_sale_id;
END;
$$;

-- 7. create_sales_return_atomic (restores original batches when restock = true; permitted when expired)
CREATE OR REPLACE FUNCTION public.create_sales_return_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_warehouse_id UUID,
  p_sale_id UUID,
  p_register_shift_id UUID,
  p_items JSONB,
  p_refund_payment_method_id UUID DEFAULT NULL,
  p_refund_amount NUMERIC(14,2) DEFAULT 0.00,
  p_idempotency_key UUID DEFAULT gen_random_uuid(),
  p_reason TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_existing_id UUID;
  v_sale RECORD;
  v_return_id UUID;
  v_return_no TEXT;
  v_item JSONB;
  v_si RECORD;
  v_qty NUMERIC(14,3);
  v_base_qty NUMERIC(14,3);
  v_restock BOOLEAN;
  v_refund_line NUMERIC(14,2);
  v_total_refund NUMERIC(14,2) := 0.00;
  v_cur_stock NUMERIC(14,3);
  v_rem NUMERIC(14,3);
  v_alloc RECORD;
  v_restore NUMERIC(14,3);
  v_pm RECORD;
  v_drawer_bal NUMERIC(14,2);
  v_cust RECORD;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'sales.return') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;

  SELECT id INTO v_existing_id FROM public.sales_returns
  WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
  IF v_existing_id IS NOT NULL THEN RETURN v_existing_id; END IF;

  SELECT * INTO v_sale FROM public.sales
  WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_sale_id AND status = 'completed'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Completed sale not found in branch'; END IF;

  v_return_no := app.next_document_number(p_business_id, p_branch_id, 'sale_return', 'SR-');

  INSERT INTO public.sales_returns (
    business_id, branch_id, warehouse_id, sale_id, register_shift_id, customer_id,
    return_number, idempotency_key, total_refund, reason,
    fbr_sync_status, processed_by
  ) VALUES (
    p_business_id, p_branch_id, p_warehouse_id, p_sale_id, p_register_shift_id, v_sale.customer_id,
    v_return_no, p_idempotency_key, 0, p_reason,
    CASE WHEN v_sale.fbr_sync_status <> 'not_applicable' THEN 'pending' ELSE 'not_applicable' END, v_uid
  ) RETURNING id INTO v_return_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) AS value
  LOOP
    SELECT si.*, p.track_inventory, p.track_batches INTO v_si
    FROM public.sale_items si
    JOIN public.product_variants pv ON pv.business_id = si.business_id AND pv.id = si.variant_id
    JOIN public.products p ON p.business_id = pv.business_id AND p.id = pv.product_id
    WHERE si.business_id = p_business_id AND si.sale_id = p_sale_id AND si.id = (v_item ->> 'sale_item_id')::UUID;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sale item not found'; END IF;

    v_qty := (v_item ->> 'quantity')::NUMERIC(14,3);
    v_base_qty := ROUND(v_qty * v_si.conversion_factor, 3);
    v_restock := COALESCE((v_item ->> 'restock')::BOOLEAN, true);
    v_refund_line := (v_item ->> 'refund_amount')::NUMERIC(14,2);
    v_total_refund := v_total_refund + v_refund_line;

    IF v_si.track_inventory AND v_restock THEN
      SELECT quantity_on_hand INTO v_cur_stock
      FROM public.inventory_balances
      WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_si.variant_id
      FOR UPDATE;

      IF v_si.track_batches THEN
        v_rem := v_base_qty;
        FOR v_alloc IN
          SELECT * FROM public.sale_item_batch_allocations
          WHERE business_id = p_business_id AND sale_item_id = v_si.id AND (base_quantity - returned_base_quantity) > 0
          ORDER BY created_at DESC
          FOR UPDATE
        LOOP
          EXIT WHEN v_rem <= 0;
          v_restore := LEAST(v_rem, v_alloc.base_quantity - v_alloc.returned_base_quantity);

          UPDATE public.sale_item_batch_allocations
          SET returned_base_quantity = returned_base_quantity + v_restore
          WHERE id = v_alloc.id;

          UPDATE public.inventory_batches
          SET available_quantity = available_quantity + v_restore, status = 'active'
          WHERE id = v_alloc.batch_id;

          v_cur_stock := v_cur_stock + v_restore;
          INSERT INTO public.stock_movements (
            business_id, warehouse_id, variant_id, batch_id, uom_id, movement_type,
            transaction_quantity, base_quantity_delta, balance_after, unit_cost, sales_return_id, created_by
          ) VALUES (
            p_business_id, p_warehouse_id, v_si.variant_id, v_alloc.batch_id, v_si.uom_id, 'sale_return',
            v_qty, v_restore, v_cur_stock, v_alloc.unit_cost, v_return_id, v_uid
          );

          INSERT INTO public.sales_return_items (
            business_id, branch_id, sales_return_id, sale_item_id, variant_id, batch_id, uom_id,
            quantity, base_quantity, restock, refund_amount
          ) VALUES (
            p_business_id, p_branch_id, v_return_id, v_si.id, v_si.variant_id, v_alloc.batch_id, v_si.uom_id,
            ROUND(v_restore / v_si.conversion_factor, 3), v_restore, true, v_refund_line
          );

          v_rem := v_rem - v_restore;
        END LOOP;

        IF v_rem > 0 THEN
          RAISE EXCEPTION 'Return quantity exceeds remaining returnable allocated batch quantity';
        END IF;

        UPDATE public.inventory_balances SET quantity_on_hand = v_cur_stock
        WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_si.variant_id;
      ELSE
        UPDATE public.inventory_balances
        SET quantity_on_hand = quantity_on_hand + v_base_qty
        WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = v_si.variant_id
        RETURNING quantity_on_hand INTO v_cur_stock;

        INSERT INTO public.stock_movements (
          business_id, warehouse_id, variant_id, uom_id, movement_type,
          transaction_quantity, base_quantity_delta, balance_after, unit_cost, sales_return_id, created_by
        ) VALUES (
          p_business_id, p_warehouse_id, v_si.variant_id, v_si.uom_id, 'sale_return',
          v_qty, v_base_qty, v_cur_stock, v_si.unit_cost, v_return_id, v_uid
        );

        INSERT INTO public.sales_return_items (
          business_id, branch_id, sales_return_id, sale_item_id, variant_id, uom_id,
          quantity, base_quantity, restock, refund_amount
        ) VALUES (
          p_business_id, p_branch_id, v_return_id, v_si.id, v_si.variant_id, v_si.uom_id,
          v_qty, v_base_qty, true, v_refund_line
        );
      END IF;
    ELSE
      INSERT INTO public.sales_return_items (
        business_id, branch_id, sales_return_id, sale_item_id, variant_id, uom_id,
        quantity, base_quantity, restock, refund_amount
      ) VALUES (
        p_business_id, p_branch_id, v_return_id, v_si.id, v_si.variant_id, v_si.uom_id,
        v_qty, v_base_qty, false, v_refund_line
      );
    END IF;
  END LOOP;

  UPDATE public.sales_returns SET total_refund = v_total_refund WHERE id = v_return_id;

  IF p_refund_amount > 0 AND p_refund_payment_method_id IS NOT NULL THEN
    SELECT * INTO v_pm FROM public.payment_methods
    WHERE business_id = p_business_id AND id = p_refund_payment_method_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Refund payment method not found'; END IF;

    INSERT INTO public.payments (
      business_id, branch_id, payment_method_id, register_shift_id, direction, sales_return_id, customer_id,
      amount, idempotency_key, received_by
    ) VALUES (
      p_business_id, p_branch_id, v_pm.id, p_register_shift_id, 'outbound', v_return_id, v_sale.customer_id,
      p_refund_amount, p_idempotency_key, v_uid
    );

    IF v_pm.is_cash AND p_register_shift_id IS NOT NULL THEN
      SELECT COALESCE(SUM(amount_delta), 0.00) INTO v_drawer_bal
      FROM public.cash_movements WHERE business_id = p_business_id AND shift_id = p_register_shift_id;
      INSERT INTO public.cash_movements (
        business_id, branch_id, shift_id, movement_type, amount_delta, balance_after, reference_type, reference_id, created_by
      ) VALUES (
        p_business_id, p_branch_id, p_register_shift_id, 'cash_refund',
        -p_refund_amount, v_drawer_bal - p_refund_amount, 'sales_return', v_return_id, v_uid
      );
    END IF;
  ELSIF v_sale.customer_id IS NOT NULL AND v_total_refund > 0 THEN
    SELECT * INTO v_cust FROM public.customers WHERE business_id = p_business_id AND id = v_sale.customer_id FOR UPDATE;
    PERFORM set_config('app.allow_balance_mutation', 'true', true);
    UPDATE public.customers SET current_balance = current_balance - v_total_refund WHERE id = v_sale.customer_id;
    INSERT INTO public.customer_ledger_entries (
      business_id, customer_id, entry_type, amount_delta, balance_after, reference_type, reference_id, created_by
    ) VALUES (
      p_business_id, v_sale.customer_id, 'sale_return', -v_total_refund, v_cust.current_balance - v_total_refund, 'sales_return', v_return_id, v_uid
    );
  END IF;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, p_branch_id, v_uid, 'sales_return.created', 'sales_return', v_return_id,
    jsonb_build_object('return_number', v_return_no, 'total_refund', v_total_refund));

  RETURN v_return_id;
END;
$$;

-- 8. create_purchase_atomic
CREATE OR REPLACE FUNCTION public.create_purchase_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_warehouse_id UUID,
  p_supplier_id UUID,
  p_items JSONB,
  p_payments JSONB DEFAULT '[]'::jsonb,
  p_discount_amount NUMERIC(14,2) DEFAULT 0.00,
  p_supplier_invoice_number TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT gen_random_uuid(),
  p_notes TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_existing_id UUID;
  v_purchase_id UUID;
  v_bill_no TEXT;
  v_subtotal NUMERIC(14,2) := 0.00;
  v_tax_total NUMERIC(14,2) := 0.00;
  v_total NUMERIC(14,2) := 0.00;
  v_paid_total NUMERIC(14,2) := 0.00;
  v_due NUMERIC(14,2) := 0.00;
  v_pay_status payment_status;
  v_item JSONB;
  v_pay JSONB;
  v_var RECORD;
  v_uom RECORD;
  v_conv NUMERIC(14,4);
  v_uom_name TEXT;
  v_qty NUMERIC(14,3);
  v_base_qty NUMERIC(14,3);
  v_unit_cost NUMERIC(14,2);
  v_base_cost NUMERIC(14,2);
  v_line_tax NUMERIC(14,2);
  v_line_total NUMERIC(14,2);
  v_pi_id UUID;
  v_batch_id UUID;
  v_cur_stock NUMERIC(14,3);
  v_sup RECORD;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'purchases.create') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);

  SELECT id INTO v_existing_id FROM public.purchases
  WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
  IF v_existing_id IS NOT NULL THEN RETURN v_existing_id; END IF;

  v_bill_no := app.next_document_number(p_business_id, p_branch_id, 'purchase', 'PUR-');

  INSERT INTO public.purchases (
    business_id, branch_id, warehouse_id, supplier_id, received_by, bill_number,
    supplier_invoice_number, idempotency_key, subtotal, discount_amount, tax_amount,
    total_amount, amount_paid, payment_status, notes
  ) VALUES (
    p_business_id, p_branch_id, p_warehouse_id, p_supplier_id, v_uid, v_bill_no,
    p_supplier_invoice_number, p_idempotency_key, 0, p_discount_amount, 0, 0, 0, 'unpaid', p_notes
  ) RETURNING id INTO v_purchase_id;

  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_items) AS value
    ORDER BY (value ->> 'variant_id')::UUID ASC
  LOOP
    SELECT pv.*, p.base_unit, p.track_inventory, p.track_batches INTO v_var
    FROM public.product_variants pv
    JOIN public.products p ON p.business_id = pv.business_id AND p.id = pv.product_id
    WHERE pv.business_id = p_business_id AND pv.id = (v_item ->> 'variant_id')::UUID;
    IF NOT FOUND THEN RAISE EXCEPTION 'Variant not found'; END IF;

    v_qty := (v_item ->> 'quantity')::NUMERIC(14,3);
    v_unit_cost := (v_item ->> 'unit_cost')::NUMERIC(14,2);
    v_line_tax := COALESCE((v_item ->> 'tax_amount')::NUMERIC(14,2), 0.00);

    IF v_item ? 'uom_id' AND NULLIF(v_item ->> 'uom_id', '') IS NOT NULL THEN
      SELECT * INTO v_uom FROM public.variant_uoms
      WHERE business_id = p_business_id AND variant_id = v_var.id AND id = (v_item ->> 'uom_id')::UUID;
      v_conv := v_uom.conversion_to_base;
      v_uom_name := v_uom.unit_name;
    ELSE
      v_conv := 1.0000;
      v_uom_name := v_var.base_unit;
    END IF;

    v_base_qty := ROUND(v_qty * v_conv, 3);
    v_base_cost := ROUND(v_unit_cost / v_conv, 2);
    v_line_total := ROUND(v_qty * v_unit_cost, 2) + v_line_tax;
    v_subtotal := v_subtotal + ROUND(v_qty * v_unit_cost, 2);
    v_tax_total := v_tax_total + v_line_tax;

    INSERT INTO public.purchase_items (
      business_id, branch_id, purchase_id, variant_id, uom_id, uom_name, conversion_factor,
      quantity, base_quantity, unit_cost, tax_amount, line_total, batch_number, expiry_date
    ) VALUES (
      p_business_id, p_branch_id, v_purchase_id, v_var.id, NULLIF(v_item ->> 'uom_id', '')::UUID, v_uom_name, v_conv,
      v_qty, v_base_qty, v_unit_cost, v_line_tax, v_line_total, v_item ->> 'batch_number',
      NULLIF(v_item ->> 'expiry_date', '')::DATE
    ) RETURNING id INTO v_pi_id;

    UPDATE public.product_variants SET cost_price = v_base_cost WHERE id = v_var.id;

    IF v_var.track_inventory THEN
      INSERT INTO public.inventory_balances (business_id, warehouse_id, variant_id, quantity_on_hand)
      VALUES (p_business_id, p_warehouse_id, v_var.id, v_base_qty)
      ON CONFLICT (business_id, warehouse_id, variant_id)
      DO UPDATE SET quantity_on_hand = public.inventory_balances.quantity_on_hand + v_base_qty
      RETURNING quantity_on_hand INTO v_cur_stock;

      v_batch_id := NULL;
      IF v_var.track_batches THEN
        IF NULLIF(v_item ->> 'batch_number', '') IS NULL THEN
          RAISE EXCEPTION 'batch_number is required for batch-tracked SKU %', v_var.sku;
        END IF;
        INSERT INTO public.inventory_batches (
          business_id, warehouse_id, variant_id, purchase_item_id, batch_number,
          expiry_date, purchase_cost, received_quantity, available_quantity, status
        ) VALUES (
          p_business_id, p_warehouse_id, v_var.id, v_pi_id, v_item ->> 'batch_number',
          NULLIF(v_item ->> 'expiry_date', '')::DATE, v_base_cost, v_base_qty, v_base_qty, 'active'
        )
        ON CONFLICT (business_id, warehouse_id, variant_id, batch_number)
        DO UPDATE SET
          received_quantity = public.inventory_batches.received_quantity + v_base_qty,
          available_quantity = public.inventory_batches.available_quantity + v_base_qty,
          status = 'active'
        RETURNING id INTO v_batch_id;
      END IF;

      INSERT INTO public.stock_movements (
        business_id, warehouse_id, variant_id, batch_id, uom_id, movement_type,
        transaction_quantity, base_quantity_delta, balance_after, unit_cost, purchase_id, created_by
      ) VALUES (
        p_business_id, p_warehouse_id, v_var.id, v_batch_id, NULLIF(v_item ->> 'uom_id', '')::UUID, 'purchase',
        v_qty, v_base_qty, v_cur_stock, v_base_cost, v_purchase_id, v_uid
      );
    END IF;
  END LOOP;

  v_total := GREATEST(v_subtotal - p_discount_amount + v_tax_total, 0);

  IF p_payments IS NOT NULL AND jsonb_array_length(p_payments) > 0 THEN
    FOR v_pay IN SELECT value FROM jsonb_array_elements(p_payments) AS value
    LOOP
      INSERT INTO public.payments (
        business_id, branch_id, payment_method_id, direction, purchase_id, supplier_id,
        amount, reference_number, idempotency_key, received_by
      ) VALUES (
        p_business_id, p_branch_id, (v_pay ->> 'payment_method_id')::UUID, 'outbound', v_purchase_id, p_supplier_id,
        (v_pay ->> 'amount')::NUMERIC(14,2), v_pay ->> 'reference_number',
        COALESCE(NULLIF(v_pay ->> 'idempotency_key', '')::UUID, gen_random_uuid()), v_uid
      );
      v_paid_total := v_paid_total + (v_pay ->> 'amount')::NUMERIC(14,2);
    END LOOP;
  END IF;

  v_due := GREATEST(v_total - v_paid_total, 0);
  v_pay_status := CASE
    WHEN v_paid_total = 0 AND v_total > 0 THEN 'unpaid'::payment_status
    WHEN v_paid_total < v_total THEN 'partial'::payment_status
    WHEN v_paid_total = v_total THEN 'paid'::payment_status
    ELSE 'overpaid'::payment_status
  END;

  IF v_due > 0 THEN
    SELECT * INTO v_sup FROM public.suppliers WHERE business_id = p_business_id AND id = p_supplier_id FOR UPDATE;
    PERFORM set_config('app.allow_balance_mutation', 'true', true);
    UPDATE public.suppliers SET current_balance = current_balance + v_due WHERE id = p_supplier_id;
    INSERT INTO public.supplier_ledger_entries (
      business_id, supplier_id, entry_type, amount_delta, balance_after, reference_type, reference_id, created_by
    ) VALUES (
      p_business_id, p_supplier_id, 'credit_purchase', v_due, v_sup.current_balance + v_due, 'purchase', v_purchase_id, v_uid
    );
  END IF;

  UPDATE public.purchases
  SET subtotal = v_subtotal, tax_amount = v_tax_total, total_amount = v_total,
      amount_paid = v_paid_total, payment_status = v_pay_status
  WHERE id = v_purchase_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, p_branch_id, v_uid, 'purchase.created', 'purchase', v_purchase_id,
    jsonb_build_object('bill_number', v_bill_no, 'total_amount', v_total));

  RETURN v_purchase_id;
END;
$$;

-- 9. create_stock_transfer_draft_atomic
CREATE OR REPLACE FUNCTION public.create_stock_transfer_draft_atomic(
  p_business_id UUID,
  p_source_warehouse_id UUID,
  p_destination_warehouse_id UUID,
  p_items JSONB,
  p_idempotency_key UUID DEFAULT gen_random_uuid(),
  p_notes TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_existing_id UUID;
  v_src_branch UUID;
  v_dst_branch UUID;
  v_seq_branch UUID;
  v_transfer_id UUID;
  v_transfer_no TEXT;
  v_item JSONB;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'inventory.transfer') OR NOT app.has_warehouse_access(p_business_id, p_source_warehouse_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);

  SELECT id INTO v_existing_id FROM public.stock_transfers
  WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
  IF v_existing_id IS NOT NULL THEN RETURN v_existing_id; END IF;

  SELECT branch_id INTO v_src_branch FROM public.warehouses WHERE business_id = p_business_id AND id = p_source_warehouse_id;
  SELECT branch_id INTO v_dst_branch FROM public.warehouses WHERE business_id = p_business_id AND id = p_destination_warehouse_id;
  IF v_src_branch IS NULL AND v_dst_branch IS NULL THEN
    SELECT id INTO v_seq_branch FROM public.branches WHERE business_id = p_business_id AND is_default = true LIMIT 1;
  ELSE
    v_seq_branch := COALESCE(v_src_branch, v_dst_branch);
  END IF;

  v_transfer_no := app.next_document_number(p_business_id, v_seq_branch, 'transfer', 'TRF-');

  INSERT INTO public.stock_transfers (
    business_id, transfer_number, source_warehouse_id, destination_warehouse_id,
    source_branch_id, destination_branch_id, status, idempotency_key, created_by, notes
  ) VALUES (
    p_business_id, v_transfer_no, p_source_warehouse_id, p_destination_warehouse_id,
    v_src_branch, v_dst_branch, 'draft', p_idempotency_key, v_uid, p_notes
  ) RETURNING id INTO v_transfer_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) AS value
  LOOP
    INSERT INTO public.stock_transfer_items (
      business_id, transfer_id, variant_id, batch_id, requested_base_quantity, notes
    ) VALUES (
      p_business_id, v_transfer_id, (v_item ->> 'variant_id')::UUID,
      NULLIF(v_item ->> 'batch_id', '')::UUID, (v_item ->> 'requested_base_quantity')::NUMERIC(14,3),
      v_item ->> 'notes'
    );
  END LOOP;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, v_src_branch, v_uid, 'stock_transfer.draft_created', 'stock_transfer', v_transfer_id,
    jsonb_build_object('transfer_number', v_transfer_no));

  RETURN v_transfer_id;
END;
$$;

-- 10. dispatch_stock_transfer_atomic (draft -> in_transit; deducts source stock atomically)
CREATE OR REPLACE FUNCTION public.dispatch_stock_transfer_atomic(
  p_business_id UUID,
  p_transfer_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_trf RECORD;
  v_ti RECORD;
  v_cur_stock NUMERIC(14,3);
  v_batch RECORD;
  v_unit_cost NUMERIC(14,2);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  SELECT * INTO v_trf FROM public.stock_transfers
  WHERE business_id = p_business_id AND id = p_transfer_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transfer not found'; END IF;

  IF NOT app.has_permission(p_business_id, 'inventory.transfer') OR NOT app.has_warehouse_access(p_business_id, v_trf.source_warehouse_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);

  IF v_trf.status = 'in_transit' THEN RETURN; END IF;
  IF v_trf.status <> 'draft' THEN RAISE EXCEPTION 'Only draft transfers can be dispatched'; END IF;

  FOR v_ti IN
    SELECT * FROM public.stock_transfer_items
    WHERE business_id = p_business_id AND transfer_id = p_transfer_id
    ORDER BY variant_id ASC
    FOR UPDATE
  LOOP
    SELECT quantity_on_hand INTO v_cur_stock
    FROM public.inventory_balances
    WHERE business_id = p_business_id AND warehouse_id = v_trf.source_warehouse_id AND variant_id = v_ti.variant_id
    FOR UPDATE;
    IF v_cur_stock IS NULL OR v_cur_stock < v_ti.requested_base_quantity THEN
      RAISE EXCEPTION 'Insufficient stock at source warehouse for variant %', v_ti.variant_id;
    END IF;

    IF v_ti.batch_id IS NOT NULL THEN
      SELECT * INTO v_batch FROM public.inventory_batches
      WHERE business_id = p_business_id AND warehouse_id = v_trf.source_warehouse_id AND id = v_ti.batch_id FOR UPDATE;
      IF NOT FOUND OR v_batch.available_quantity < v_ti.requested_base_quantity THEN
        RAISE EXCEPTION 'Insufficient batch stock at source warehouse';
      END IF;
      UPDATE public.inventory_batches
      SET available_quantity = available_quantity - v_ti.requested_base_quantity,
          status = CASE WHEN available_quantity - v_ti.requested_base_quantity = 0 THEN 'depleted' ELSE 'active' END
      WHERE id = v_batch.id;
      v_unit_cost := v_batch.purchase_cost;
    ELSE
      SELECT cost_price INTO v_unit_cost
      FROM public.product_variants
      WHERE business_id = p_business_id AND id = v_ti.variant_id;
    END IF;

    UPDATE public.inventory_balances
    SET quantity_on_hand = quantity_on_hand - v_ti.requested_base_quantity
    WHERE business_id = p_business_id AND warehouse_id = v_trf.source_warehouse_id AND variant_id = v_ti.variant_id
    RETURNING quantity_on_hand INTO v_cur_stock;

    UPDATE public.stock_transfer_items
    SET dispatched_base_quantity = v_ti.requested_base_quantity,
        unit_cost = COALESCE(v_unit_cost, 0.00)
    WHERE id = v_ti.id;

    INSERT INTO public.stock_movements (
      business_id, warehouse_id, variant_id, batch_id, movement_type,
      transaction_quantity, base_quantity_delta, balance_after, transfer_id, created_by
    ) VALUES (
      p_business_id, v_trf.source_warehouse_id, v_ti.variant_id, v_ti.batch_id, 'transfer_out',
      v_ti.requested_base_quantity, -v_ti.requested_base_quantity, v_cur_stock, p_transfer_id, v_uid
    );
  END LOOP;

  UPDATE public.stock_transfers
  SET status = 'in_transit', dispatched_by = v_uid, dispatched_at = now()
  WHERE id = p_transfer_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id)
  VALUES (p_business_id, v_trf.source_branch_id, v_uid, 'stock_transfer.dispatched', 'stock_transfer', p_transfer_id);
END;
$$;

-- 11. receive_stock_transfer_atomic (partial/full receiving with idempotency, accepted, damaged, missing)
CREATE OR REPLACE FUNCTION public.receive_stock_transfer_atomic(
  p_business_id UUID,
  p_transfer_id UUID,
  p_received_items JSONB,
  p_finalize BOOLEAN DEFAULT true,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS transfer_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_trf RECORD;
  v_item JSONB;
  v_ti RECORD;
  v_acc NUMERIC(14,3);
  v_dmg NUMERIC(14,3);
  v_mis NUMERIC(14,3);
  v_cur_stock NUMERIC(14,3);
  v_src_batch RECORD;
  v_dst_batch_id UUID;
  v_all_done BOOLEAN;
  v_new_status transfer_status;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'p_idempotency_key is required for stock transfer receiving';
  END IF;
  SELECT * INTO v_trf FROM public.stock_transfers
  WHERE business_id = p_business_id AND id = p_transfer_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transfer not found'; END IF;

  IF NOT app.has_permission(p_business_id, 'inventory.transfer') OR NOT app.has_warehouse_access(p_business_id, v_trf.destination_warehouse_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;

  -- Idempotency check for retries of the same partial/full receiving request
  IF p_idempotency_key = ANY(v_trf.receiving_idempotency_keys) THEN
    RETURN v_trf.status;
  END IF;

  IF v_trf.status NOT IN ('in_transit', 'partially_received') THEN
    RAISE EXCEPTION 'Transfer must be in_transit or partially_received';
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_received_items) AS value
  LOOP
    SELECT * INTO v_ti FROM public.stock_transfer_items
    WHERE business_id = p_business_id AND transfer_id = p_transfer_id AND id = (v_item ->> 'transfer_item_id')::UUID
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Transfer item not found'; END IF;

    v_acc := COALESCE((v_item ->> 'accepted_base_quantity')::NUMERIC(14,3), 0);
    v_dmg := COALESCE((v_item ->> 'damaged_base_quantity')::NUMERIC(14,3), 0);
    v_mis := COALESCE((v_item ->> 'missing_base_quantity')::NUMERIC(14,3), 0);

    IF (v_ti.accepted_base_quantity + v_ti.damaged_base_quantity + v_ti.missing_base_quantity + v_acc + v_dmg + v_mis) > v_ti.dispatched_base_quantity THEN
      RAISE EXCEPTION 'Received + damaged + missing exceeds dispatched quantity for item %', v_ti.id;
    END IF;

    UPDATE public.stock_transfer_items
    SET accepted_base_quantity = accepted_base_quantity + v_acc,
        damaged_base_quantity = damaged_base_quantity + v_dmg,
        missing_base_quantity = missing_base_quantity + v_mis
    WHERE id = v_ti.id;

    IF v_acc > 0 THEN
      INSERT INTO public.inventory_balances (business_id, warehouse_id, variant_id, quantity_on_hand)
      VALUES (p_business_id, v_trf.destination_warehouse_id, v_ti.variant_id, v_acc)
      ON CONFLICT (business_id, warehouse_id, variant_id)
      DO UPDATE SET quantity_on_hand = public.inventory_balances.quantity_on_hand + v_acc
      RETURNING quantity_on_hand INTO v_cur_stock;

      v_dst_batch_id := NULL;
      IF v_ti.batch_id IS NOT NULL THEN
        SELECT * INTO v_src_batch FROM public.inventory_batches WHERE id = v_ti.batch_id;
        INSERT INTO public.inventory_batches (
          business_id, warehouse_id, variant_id, batch_number, manufactured_date, expiry_date,
          purchase_cost, received_quantity, available_quantity, status
        ) VALUES (
          p_business_id, v_trf.destination_warehouse_id, v_ti.variant_id, v_src_batch.batch_number,
          v_src_batch.manufactured_date, v_src_batch.expiry_date, v_src_batch.purchase_cost, v_acc, v_acc, 'active'
        )
        ON CONFLICT (business_id, warehouse_id, variant_id, batch_number)
        DO UPDATE SET
          received_quantity = public.inventory_batches.received_quantity + v_acc,
          available_quantity = public.inventory_batches.available_quantity + v_acc,
          status = 'active'
        RETURNING id INTO v_dst_batch_id;
      END IF;

      INSERT INTO public.stock_movements (
        business_id, warehouse_id, variant_id, batch_id, movement_type,
        transaction_quantity, base_quantity_delta, balance_after, unit_cost, transfer_id, created_by
      ) VALUES (
        p_business_id, v_trf.destination_warehouse_id, v_ti.variant_id, v_dst_batch_id, 'transfer_in',
        v_acc, v_acc, v_cur_stock, v_ti.unit_cost, p_transfer_id, v_uid
      );
    END IF;
  END LOOP;

  SELECT NOT EXISTS (
    SELECT 1 FROM public.stock_transfer_items
    WHERE transfer_id = p_transfer_id
      AND (accepted_base_quantity + damaged_base_quantity + missing_base_quantity) < dispatched_base_quantity
  ) INTO v_all_done;

  v_new_status := CASE WHEN p_finalize AND v_all_done THEN 'received'::transfer_status ELSE 'partially_received'::transfer_status END;

  UPDATE public.stock_transfers
  SET status = v_new_status,
      received_by = v_uid,
      received_at = now(),
      receiving_idempotency_keys = array_append(receiving_idempotency_keys, p_idempotency_key)
  WHERE id = p_transfer_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, v_trf.destination_branch_id, v_uid, 'stock_transfer.received', 'stock_transfer', p_transfer_id,
    jsonb_build_object('status', v_new_status));

  RETURN v_new_status;
END;
$$;

-- 12. cancel_stock_transfer_atomic (only before dispatch)
CREATE OR REPLACE FUNCTION public.cancel_stock_transfer_atomic(
  p_business_id UUID,
  p_transfer_id UUID,
  p_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_trf RECORD;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  SELECT * INTO v_trf FROM public.stock_transfers
  WHERE business_id = p_business_id AND id = p_transfer_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transfer not found'; END IF;

  IF NOT app.has_permission(p_business_id, 'inventory.transfer') OR NOT app.has_warehouse_access(p_business_id, v_trf.source_warehouse_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  IF v_trf.status <> 'draft' THEN
    RAISE EXCEPTION 'Transfer can only be canceled while in draft status';
  END IF;

  UPDATE public.stock_transfers
  SET status = 'canceled', canceled_by = v_uid, canceled_at = now(), notes = COALESCE(p_reason, notes)
  WHERE id = p_transfer_id;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, v_trf.source_branch_id, v_uid, 'stock_transfer.canceled', 'stock_transfer', p_transfer_id,
    jsonb_build_object('reason', p_reason));
END;
$$;

-- 13. adjust_stock_atomic
CREATE OR REPLACE FUNCTION public.adjust_stock_atomic(
  p_business_id UUID,
  p_warehouse_id UUID,
  p_variant_id UUID,
  p_base_quantity_delta NUMERIC(14,3),
  p_batch_id UUID DEFAULT NULL,
  p_notes TEXT DEFAULT NULL
)
RETURNS NUMERIC(14,3)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_branch_id UUID;
  v_cur_stock NUMERIC(14,3);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'inventory.adjust') OR NOT app.has_warehouse_access(p_business_id, p_warehouse_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);
  IF p_base_quantity_delta = 0 THEN RAISE EXCEPTION 'Adjustment delta cannot be zero'; END IF;

  SELECT branch_id INTO v_branch_id FROM public.warehouses WHERE business_id = p_business_id AND id = p_warehouse_id;

  INSERT INTO public.inventory_balances (business_id, warehouse_id, variant_id, quantity_on_hand)
  VALUES (p_business_id, p_warehouse_id, p_variant_id, 0)
  ON CONFLICT (business_id, warehouse_id, variant_id) DO NOTHING;

  SELECT quantity_on_hand INTO v_cur_stock
  FROM public.inventory_balances
  WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = p_variant_id
  FOR UPDATE;

  IF v_cur_stock + p_base_quantity_delta < 0 THEN
    RAISE EXCEPTION 'Adjustment would result in negative stock';
  END IF;

  IF p_batch_id IS NOT NULL THEN
    UPDATE public.inventory_batches
    SET available_quantity = available_quantity + p_base_quantity_delta,
        status = CASE WHEN available_quantity + p_base_quantity_delta = 0 THEN 'depleted' ELSE 'active' END
    WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND id = p_batch_id;
  END IF;

  UPDATE public.inventory_balances
  SET quantity_on_hand = quantity_on_hand + p_base_quantity_delta
  WHERE business_id = p_business_id AND warehouse_id = p_warehouse_id AND variant_id = p_variant_id
  RETURNING quantity_on_hand INTO v_cur_stock;

  INSERT INTO public.stock_movements (
    business_id, warehouse_id, variant_id, batch_id, movement_type,
    transaction_quantity, base_quantity_delta, balance_after, notes, created_by
  ) VALUES (
    p_business_id, p_warehouse_id, p_variant_id, p_batch_id, 'adjustment',
    ABS(p_base_quantity_delta), p_base_quantity_delta, v_cur_stock, p_notes, v_uid
  );

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, v_branch_id, v_uid, 'inventory.adjusted', 'inventory_balance', p_variant_id,
    jsonb_build_object('delta', p_base_quantity_delta, 'balance_after', v_cur_stock, 'notes', p_notes));

  RETURN v_cur_stock;
END;
$$;

-- 14. record_payment_atomic (customer/supplier khata settlement; permitted when expired)
CREATE OR REPLACE FUNCTION public.record_payment_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_payment_method_id UUID,
  p_direction TEXT,
  p_amount NUMERIC(14,2),
  p_customer_id UUID DEFAULT NULL,
  p_supplier_id UUID DEFAULT NULL,
  p_register_shift_id UUID DEFAULT NULL,
  p_reference_number TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT gen_random_uuid(),
  p_notes TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_existing_id UUID;
  v_pay_id UUID;
  v_pm RECORD;
  v_cust RECORD;
  v_sup RECORD;
  v_drawer_bal NUMERIC(14,2);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'payments.record') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;

  SELECT id INTO v_existing_id FROM public.payments
  WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
  IF v_existing_id IS NOT NULL THEN RETURN v_existing_id; END IF;

  SELECT * INTO v_pm FROM public.payment_methods WHERE business_id = p_business_id AND id = p_payment_method_id AND is_active = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment method not found'; END IF;

  INSERT INTO public.payments (
    business_id, branch_id, payment_method_id, register_shift_id, direction,
    customer_id, supplier_id, amount, reference_number, idempotency_key, received_by, notes
  ) VALUES (
    p_business_id, p_branch_id, p_payment_method_id, p_register_shift_id, p_direction,
    p_customer_id, p_supplier_id, p_amount, p_reference_number, p_idempotency_key, v_uid, p_notes
  ) RETURNING id INTO v_pay_id;

  IF p_direction = 'inbound' AND p_customer_id IS NOT NULL THEN
    SELECT * INTO v_cust FROM public.customers WHERE business_id = p_business_id AND id = p_customer_id FOR UPDATE;
    PERFORM set_config('app.allow_balance_mutation', 'true', true);
    UPDATE public.customers SET current_balance = current_balance - p_amount WHERE id = p_customer_id;
    INSERT INTO public.customer_ledger_entries (
      business_id, customer_id, entry_type, amount_delta, balance_after, reference_type, reference_id, notes, created_by
    ) VALUES (
      p_business_id, p_customer_id, 'payment', -p_amount, v_cust.current_balance - p_amount, 'payment', v_pay_id, p_notes, v_uid
    );
  ELSIF p_direction = 'outbound' AND p_supplier_id IS NOT NULL THEN
    SELECT * INTO v_sup FROM public.suppliers WHERE business_id = p_business_id AND id = p_supplier_id FOR UPDATE;
    PERFORM set_config('app.allow_balance_mutation', 'true', true);
    UPDATE public.suppliers SET current_balance = current_balance - p_amount WHERE id = p_supplier_id;
    INSERT INTO public.supplier_ledger_entries (
      business_id, supplier_id, entry_type, amount_delta, balance_after, reference_type, reference_id, notes, created_by
    ) VALUES (
      p_business_id, p_supplier_id, 'payment', -p_amount, v_sup.current_balance - p_amount, 'payment', v_pay_id, p_notes, v_uid
    );
  END IF;

  IF v_pm.is_cash AND p_register_shift_id IS NOT NULL THEN
    SELECT COALESCE(SUM(amount_delta), 0.00) INTO v_drawer_bal
    FROM public.cash_movements WHERE business_id = p_business_id AND shift_id = p_register_shift_id;
    INSERT INTO public.cash_movements (
      business_id, branch_id, shift_id, movement_type, amount_delta, balance_after, reference_type, reference_id, created_by
    ) VALUES (
      p_business_id, p_branch_id, p_register_shift_id,
      CASE WHEN p_direction = 'inbound' THEN 'cash_in' ELSE 'cash_out' END,
      CASE WHEN p_direction = 'inbound' THEN p_amount ELSE -p_amount END,
      v_drawer_bal + CASE WHEN p_direction = 'inbound' THEN p_amount ELSE -p_amount END,
      'payment', v_pay_id, v_uid
    );
  END IF;

  RETURN v_pay_id;
END;
$$;

-- 15. create_expense_atomic
CREATE OR REPLACE FUNCTION public.create_expense_atomic(
  p_business_id UUID,
  p_branch_id UUID,
  p_category_id UUID,
  p_payment_method_id UUID,
  p_amount NUMERIC(14,2),
  p_description TEXT,
  p_register_shift_id UUID DEFAULT NULL,
  p_expense_date DATE DEFAULT CURRENT_DATE,
  p_receipt_reference TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_exp_id UUID;
  v_pm RECORD;
  v_drawer_bal NUMERIC(14,2);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Unauthenticated'; END IF;
  IF NOT app.has_permission(p_business_id, 'expenses.manage') OR NOT app.has_branch_access(p_business_id, p_branch_id) THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  PERFORM app.assert_subscription_writable(p_business_id);

  SELECT * INTO v_pm FROM public.payment_methods WHERE business_id = p_business_id AND id = p_payment_method_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment method not found'; END IF;

  INSERT INTO public.expenses (
    business_id, branch_id, category_id, payment_method_id, register_shift_id,
    amount, expense_date, description, receipt_reference, created_by
  ) VALUES (
    p_business_id, p_branch_id, p_category_id, p_payment_method_id, p_register_shift_id,
    p_amount, p_expense_date, p_description, p_receipt_reference, v_uid
  ) RETURNING id INTO v_exp_id;

  IF v_pm.is_cash AND p_register_shift_id IS NOT NULL THEN
    SELECT COALESCE(SUM(amount_delta), 0.00) INTO v_drawer_bal
    FROM public.cash_movements WHERE business_id = p_business_id AND shift_id = p_register_shift_id;
    INSERT INTO public.cash_movements (
      business_id, branch_id, shift_id, movement_type, amount_delta, balance_after, reference_type, reference_id, created_by
    ) VALUES (
      p_business_id, p_branch_id, p_register_shift_id, 'expense_payout',
      -p_amount, v_drawer_bal - p_amount, 'expense', v_exp_id, v_uid
    );
  END IF;

  INSERT INTO public.audit_logs (business_id, branch_id, actor_user_id, action, entity_type, entity_id, new_data)
  VALUES (p_business_id, p_branch_id, v_uid, 'expense.created', 'expense', v_exp_id,
    jsonb_build_object('amount', p_amount, 'description', p_description));

  RETURN v_exp_id;
END;
$$;

-- 16. log_fbr_submission (service_role ONLY)
CREATE OR REPLACE FUNCTION public.log_fbr_submission(
  p_business_id UUID,
  p_branch_id UUID,
  p_sale_id UUID,
  p_sales_return_id UUID,
  p_attempt_number INT,
  p_request_payload JSONB,
  p_response_payload JSONB,
  p_http_status INT,
  p_fbr_invoice_number TEXT,
  p_fbr_qr_data TEXT,
  p_status TEXT,
  p_error_message TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_log_id UUID;
BEGIN
  INSERT INTO public.fbr_submission_logs (
    business_id, branch_id, sale_id, sales_return_id, attempt_number,
    request_payload, response_payload, http_status, fbr_invoice_number, status, error_message
  ) VALUES (
    p_business_id, p_branch_id, p_sale_id, p_sales_return_id, p_attempt_number,
    p_request_payload, p_response_payload, p_http_status, p_fbr_invoice_number, p_status, p_error_message
  ) RETURNING id INTO v_log_id;

  IF p_sale_id IS NOT NULL THEN
    UPDATE public.sales
    SET fbr_sync_status = p_status,
        fbr_invoice_number = COALESCE(p_fbr_invoice_number, fbr_invoice_number),
        fbr_qr_data = COALESCE(p_fbr_qr_data, fbr_qr_data),
        fbr_synced_at = CASE WHEN p_status = 'submitted' THEN now() ELSE fbr_synced_at END
    WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_sale_id;
  ELSIF p_sales_return_id IS NOT NULL THEN
    UPDATE public.sales_returns
    SET fbr_sync_status = p_status,
        fbr_invoice_number = COALESCE(p_fbr_invoice_number, fbr_invoice_number),
        fbr_qr_data = COALESCE(p_fbr_qr_data, fbr_qr_data),
        fbr_synced_at = CASE WHEN p_status = 'submitted' THEN now() ELSE fbr_synced_at END
    WHERE business_id = p_business_id AND branch_id = p_branch_id AND id = p_sales_return_id;
  END IF;

  RETURN v_log_id;
END;
$$;

-- 17. admin_manage_subscription (Platform Super Admin ONLY)
CREATE OR REPLACE FUNCTION public.admin_manage_subscription(
  p_business_id UUID,
  p_new_status subscription_status,
  p_new_plan_id UUID DEFAULT NULL,
  p_period_end TIMESTAMPTZ DEFAULT NULL,
  p_grace_ends_at TIMESTAMPTZ DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_sub public.subscriptions%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT app.is_platform_admin() THEN
    RAISE EXCEPTION 'Platform Super Admin access required';
  END IF;

  SELECT * INTO v_sub FROM public.subscriptions WHERE business_id = p_business_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;

  UPDATE public.subscriptions
  SET status = p_new_status,
      plan_id = COALESCE(p_new_plan_id, plan_id),
      current_period_end = COALESCE(p_period_end, current_period_end),
      grace_ends_at = p_grace_ends_at,
      canceled_at = CASE WHEN p_new_status = 'canceled' THEN now() ELSE canceled_at END
  WHERE id = v_sub.id;

  INSERT INTO public.subscription_audit_logs (
    business_id, subscription_id, actor_user_id, action,
    previous_status, new_status, previous_plan_id, new_plan_id, reason
  ) VALUES (
    p_business_id, v_sub.id, v_uid, 'admin.subscription_updated',
    v_sub.status, p_new_status, v_sub.plan_id, COALESCE(p_new_plan_id, v_sub.plan_id), p_reason
  );
END;
$$;

-- Explicit EXECUTE grants & revokes
REVOKE ALL ON FUNCTION app.next_document_number(UUID, UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.register_business(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.transfer_business_ownership(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.open_register_shift_atomic(UUID, UUID, UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.record_cash_movement_atomic(UUID, UUID, UUID, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.close_register_shift_atomic(UUID, UUID, UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_sale_atomic(UUID, UUID, UUID, UUID, UUID, JSONB, JSONB, NUMERIC, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_sales_return_atomic(UUID, UUID, UUID, UUID, UUID, JSONB, UUID, NUMERIC, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_purchase_atomic(UUID, UUID, UUID, UUID, JSONB, JSONB, NUMERIC, TEXT, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_stock_transfer_draft_atomic(UUID, UUID, UUID, JSONB, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dispatch_stock_transfer_atomic(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.receive_stock_transfer_atomic(UUID, UUID, JSONB, BOOLEAN, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.cancel_stock_transfer_atomic(UUID, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.adjust_stock_atomic(UUID, UUID, UUID, NUMERIC, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.record_payment_atomic(UUID, UUID, UUID, TEXT, NUMERIC, UUID, UUID, UUID, TEXT, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_expense_atomic(UUID, UUID, UUID, UUID, NUMERIC, TEXT, UUID, DATE, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.log_fbr_submission(UUID, UUID, UUID, UUID, INT, JSONB, JSONB, INT, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_manage_subscription(UUID, subscription_status, UUID, TIMESTAMPTZ, TIMESTAMPTZ, TEXT) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.register_business(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_business_ownership(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.open_register_shift_atomic(UUID, UUID, UUID, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_cash_movement_atomic(UUID, UUID, UUID, TEXT, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.close_register_shift_atomic(UUID, UUID, UUID, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_sale_atomic(UUID, UUID, UUID, UUID, UUID, JSONB, JSONB, NUMERIC, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_sales_return_atomic(UUID, UUID, UUID, UUID, UUID, JSONB, UUID, NUMERIC, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_purchase_atomic(UUID, UUID, UUID, UUID, JSONB, JSONB, NUMERIC, TEXT, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_stock_transfer_draft_atomic(UUID, UUID, UUID, JSONB, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dispatch_stock_transfer_atomic(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.receive_stock_transfer_atomic(UUID, UUID, JSONB, BOOLEAN, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_stock_transfer_atomic(UUID, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.adjust_stock_atomic(UUID, UUID, UUID, NUMERIC, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_payment_atomic(UUID, UUID, UUID, TEXT, NUMERIC, UUID, UUID, UUID, TEXT, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_expense_atomic(UUID, UUID, UUID, UUID, NUMERIC, TEXT, UUID, DATE, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.log_fbr_submission(UUID, UUID, UUID, UUID, INT, JSONB, JSONB, INT, TEXT, TEXT, TEXT, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.admin_manage_subscription(UUID, subscription_status, UUID, TIMESTAMPTZ, TIMESTAMPTZ, TEXT) TO authenticated;
