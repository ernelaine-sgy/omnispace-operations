BEGIN;

-- =====================================================
-- Migration 009: Enable RLS and configure security
-- ProGear Sports Center
-- =====================================================

-- SECTION 1: SECURITY HELPER FUNCTIONS
-- =====================================================

-- Checks whether the authenticated user is active staff.
CREATE OR REPLACE FUNCTION public.is_active_staff()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.staff AS s
        WHERE s.auth_user_id = (SELECT auth.uid())
          AND s.is_active = true
    );
$function$;


-- Checks whether the authenticated user has an
-- allowed active staff role.
CREATE OR REPLACE FUNCTION public.has_staff_role(
    allowed_roles text[]
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.staff AS s
        WHERE s.auth_user_id = (SELECT auth.uid())
          AND s.is_active = true
          AND s.role = ANY(allowed_roles)
    );
$function$;


-- Checks whether the authenticated customer owns
-- the specified customer record.
CREATE OR REPLACE FUNCTION public.owns_customer_record(
    target_customer_id bigint
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.customers AS c
        WHERE c.id = target_customer_id
          AND c.auth_user_id = (SELECT auth.uid())
    );
$function$;


-- Restrict helper function execution.
REVOKE ALL ON FUNCTION public.is_active_staff()
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.has_staff_role(text[])
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.owns_customer_record(bigint)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.is_active_staff()
TO authenticated;

GRANT EXECUTE ON FUNCTION public.has_staff_role(text[])
TO authenticated;

GRANT EXECUTE ON FUNCTION public.owns_customer_record(bigint)
TO authenticated;


-- SECTION 2: ENABLE ROW LEVEL SECURITY
-- =====================================================

ALTER TABLE public.departments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activity_classifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activity_classification_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.brands ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_activities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_audiences ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_variants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sale_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.returns ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.return_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff ENABLE ROW LEVEL SECURITY;


-- =====================================================
-- SECTION 3: PUBLIC CATALOG POLICIES
-- =====================================================

-- Departments
DROP POLICY IF EXISTS "Public can view departments"
ON public.departments;

CREATE POLICY "Public can view departments"
ON public.departments
FOR SELECT
TO anon, authenticated
USING (true);


-- Brands
DROP POLICY IF EXISTS "Public can view brands"
ON public.brands;

CREATE POLICY "Public can view brands"
ON public.brands
FOR SELECT
TO anon, authenticated
USING (true);


-- Activities
DROP POLICY IF EXISTS "Public can view activities"
ON public.activities;

CREATE POLICY "Public can view activities"
ON public.activities
FOR SELECT
TO anon, authenticated
USING (true);


-- Activity classifications
DROP POLICY IF EXISTS "Public can view activity classifications"
ON public.activity_classifications;

CREATE POLICY "Public can view activity classifications"
ON public.activity_classifications
FOR SELECT
TO anon, authenticated
USING (true);


-- Activity classification map
DROP POLICY IF EXISTS "Public can view activity classification map"
ON public.activity_classification_map;

CREATE POLICY "Public can view activity classification map"
ON public.activity_classification_map
FOR SELECT
TO anon, authenticated
USING (true);


-- Product activities
DROP POLICY IF EXISTS "Public can view product activities"
ON public.product_activities;

CREATE POLICY "Public can view product activities"
ON public.product_activities
FOR SELECT
TO anon, authenticated
USING (true);


-- Product audiences
DROP POLICY IF EXISTS "Public can view product audiences"
ON public.product_audiences;

CREATE POLICY "Public can view product audiences"
ON public.product_audiences
FOR SELECT
TO anon, authenticated
USING (true);


-- Active products only
DROP POLICY IF EXISTS "Public can view active products"
ON public.products;

CREATE POLICY "Public can view active products"
ON public.products
FOR SELECT
TO anon, authenticated
USING (is_active = true);


-- Active variants belonging to active products only
DROP POLICY IF EXISTS "Public can view active variants"
ON public.product_variants;

CREATE POLICY "Public can view active variants"
ON public.product_variants
FOR SELECT
TO anon, authenticated
USING (
    is_active = true
    AND EXISTS (
        SELECT 1
        FROM public.products AS p
        WHERE p.id = product_variants.product_id
          AND p.is_active = true
    )
);


-- =====================================================
-- SECTION 4: STAFF POLICIES
-- =====================================================

-- Active staff can view their own profile.
DROP POLICY IF EXISTS "Staff can view their own profile"
ON public.staff;

CREATE POLICY "Staff can view their own profile"
ON public.staff
FOR SELECT
TO authenticated
USING (
    auth_user_id = (SELECT auth.uid())
    AND is_active = true
);


-- Admin and Manager can view the staff directory.
DROP POLICY IF EXISTS "Management can view staff directory"
ON public.staff;

CREATE POLICY "Management can view staff directory"
ON public.staff
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager']::text[]
    ))
);


-- =====================================================
-- SECTION 5: CUSTOMER AND SALES POLICIES
-- =====================================================

-- Customers can view their own profile.
DROP POLICY IF EXISTS "Customers can view their own profile"
ON public.customers;

CREATE POLICY "Customers can view their own profile"
ON public.customers
FOR SELECT
TO authenticated
USING (
    (SELECT public.owns_customer_record(customers.id))
);


-- Authorized staff can view customers.
DROP POLICY IF EXISTS "Authorized staff can view customers"
ON public.customers;

CREATE POLICY "Authorized staff can view customers"
ON public.customers
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Sales Staff']::text[]
    ))
);


-- Customers can view their own sales.
DROP POLICY IF EXISTS "Customers can view their own sales"
ON public.sales;

CREATE POLICY "Customers can view their own sales"
ON public.sales
FOR SELECT
TO authenticated
USING (
    (SELECT public.owns_customer_record(sales.customer_id))
);


-- Authorized staff can view sales.
DROP POLICY IF EXISTS "Authorized staff can view sales"
ON public.sales;

CREATE POLICY "Authorized staff can view sales"
ON public.sales
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Sales Staff']::text[]
    ))
);


-- Customers can view their own sale items.
DROP POLICY IF EXISTS "Customers can view their own sale items"
ON public.sale_items;

CREATE POLICY "Customers can view their own sale items"
ON public.sale_items
FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.sales AS s
        WHERE s.id = sale_items.sale_id
          AND (SELECT public.owns_customer_record(s.customer_id))
    )
);


-- Authorized staff can view sale items.
DROP POLICY IF EXISTS "Authorized staff can view sale items"
ON public.sale_items;

CREATE POLICY "Authorized staff can view sale items"
ON public.sale_items
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Sales Staff']::text[]
    ))
);


-- =====================================================
-- SECTION 6: RETURNS POLICIES
-- =====================================================

-- Customers can view returns belonging to their sales.
DROP POLICY IF EXISTS "Customers can view their own returns"
ON public.returns;

CREATE POLICY "Customers can view their own returns"
ON public.returns
FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.sales AS s
        WHERE s.id = returns.sale_id
          AND (SELECT public.owns_customer_record(s.customer_id))
    )
);


-- Authorized staff can view returns.
DROP POLICY IF EXISTS "Authorized staff can view returns"
ON public.returns;

CREATE POLICY "Authorized staff can view returns"
ON public.returns
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Sales Staff']::text[]
    ))
);


-- Customers can view return items belonging to their sales.
DROP POLICY IF EXISTS "Customers can view their own return items"
ON public.return_items;

CREATE POLICY "Customers can view their own return items"
ON public.return_items
FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.returns AS r
        JOIN public.sales AS s
          ON s.id = r.sale_id
        WHERE r.id = return_items.return_id
          AND (SELECT public.owns_customer_record(s.customer_id))
    )
);


-- Authorized staff can view return items.
DROP POLICY IF EXISTS "Authorized staff can view return items"
ON public.return_items;

CREATE POLICY "Authorized staff can view return items"
ON public.return_items
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Sales Staff']::text[]
    ))
);


-- =====================================================
-- SECTION 7: INVENTORY AND PURCHASING POLICIES
-- =====================================================

-- Suppliers
DROP POLICY IF EXISTS "Authorized staff can view suppliers"
ON public.suppliers;

CREATE POLICY "Authorized staff can view suppliers"
ON public.suppliers
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Inventory Staff']::text[]
    ))
);


-- Purchases
DROP POLICY IF EXISTS "Authorized staff can view purchases"
ON public.purchases;

CREATE POLICY "Authorized staff can view purchases"
ON public.purchases
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Inventory Staff']::text[]
    ))
);


-- Purchase items
DROP POLICY IF EXISTS "Authorized staff can view purchase items"
ON public.purchase_items;

CREATE POLICY "Authorized staff can view purchase items"
ON public.purchase_items
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Inventory Staff']::text[]
    ))
);


-- Inventory movements
DROP POLICY IF EXISTS "Authorized staff can view inventory movements"
ON public.inventory_movements;

CREATE POLICY "Authorized staff can view inventory movements"
ON public.inventory_movements
FOR SELECT
TO authenticated
USING (
    (SELECT public.has_staff_role(
        ARRAY['Admin', 'Manager', 'Inventory Staff']::text[]
    ))
);


-- =====================================================
-- SECTION 8: TABLE AND SEQUENCE PRIVILEGES
-- =====================================================

-- Remove existing direct privileges from client roles.
REVOKE ALL PRIVILEGES
ON ALL TABLES IN SCHEMA public
FROM anon, authenticated;


-- Authenticated users may SELECT from all 19 tables.
-- RLS determines which rows they can actually see.
GRANT SELECT ON TABLE
    public.departments,
    public.activity_classifications,
    public.activities,
    public.activity_classification_map,
    public.brands,
    public.products,
    public.product_activities,
    public.product_audiences,
    public.product_variants,
    public.suppliers,
    public.purchases,
    public.purchase_items,
    public.inventory_movements,
    public.customers,
    public.sales,
    public.sale_items,
    public.returns,
    public.return_items,
    public.staff
TO authenticated;


-- Anonymous visitors may SELECT only public catalog tables.
GRANT SELECT ON TABLE
    public.departments,
    public.activity_classifications,
    public.activities,
    public.activity_classification_map,
    public.brands,
    public.products,
    public.product_activities,
    public.product_audiences,
    public.product_variants
TO anon;


-- Prevent direct client access to existing sequences.
REVOKE ALL PRIVILEGES
ON ALL SEQUENCES IN SCHEMA public
FROM anon, authenticated;


-- =====================================================
-- END OF MIGRATION 009
-- =====================================================

COMMIT;