create table public.torto_account_state (
  user_id uuid primary key references auth.users(id) on delete cascade,
  state jsonb not null check (jsonb_typeof(state) = 'object' and state->>'version' = '1' and octet_length(state::text) <= 500000),
  revision bigint not null default 1 check (revision > 0)
);
alter table public.torto_account_state enable row level security;
revoke all on public.torto_account_state from public, anon, authenticated;
grant select, insert, update on public.torto_account_state to authenticated;
create policy "Read own Torto state" on public.torto_account_state for select to authenticated using ((select auth.uid()) = user_id);
create policy "Insert own Torto state" on public.torto_account_state for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "Update own Torto state" on public.torto_account_state for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
