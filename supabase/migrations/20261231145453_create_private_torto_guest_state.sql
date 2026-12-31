create table public.torto_guest_state (
  device_hash text primary key check (device_hash ~ '^[0-9a-f]{64}$'),
  state jsonb not null check (jsonb_typeof(state) = 'object' and octet_length(state::text) <= 98304),
  revision bigint not null default 0 check (revision >= 0),
  updated_at timestamptz not null default now()
);
alter table public.torto_guest_state enable row level security;
revoke all on table public.torto_guest_state from public, anon, authenticated;
grant select, insert, update on table public.torto_guest_state to service_role;
comment on table public.torto_guest_state is 'Torto private guest state. Access only through the guest-sync Edge Function after device credential verification.';
