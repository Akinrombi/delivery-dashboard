-- Allow signed-in vendor owners to toggle only the store availability fields.
-- Row ownership remains enforced by the existing vendors UPDATE RLS policy.
GRANT UPDATE (is_open, accepting_orders)
ON TABLE public.vendors
TO authenticated;
