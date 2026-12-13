ALTER TABLE public.staff
ADD COLUMN IF NOT EXISTS auth_user_id uuid
UNIQUE REFERENCES auth.users(id)
ON DELETE SET NULL;