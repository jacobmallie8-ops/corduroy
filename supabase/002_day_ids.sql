-- Lets the app save each ski day once and update it later.
alter table public.ski_days add column if not exists client_id text;
create unique index if not exists ski_days_user_client on public.ski_days (user_id, client_id);
