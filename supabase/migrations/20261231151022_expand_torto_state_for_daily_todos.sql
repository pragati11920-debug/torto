alter table public.torto_guest_state
  drop constraint torto_guest_state_state_check,
  add constraint torto_guest_state_state_check
    check (jsonb_typeof(state) = 'object' and octet_length(state::text) <= 524288);
