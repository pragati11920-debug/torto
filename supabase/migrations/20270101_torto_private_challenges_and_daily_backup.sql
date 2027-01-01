
create table public.torto_account_backups (
 user_id uuid not null references auth.users(id) on delete cascade,
 backup_day date not null,
 state jsonb not null,
 created_at timestamptz not null default now(),
 primary key(user_id,backup_day)
);
alter table public.torto_account_backups enable row level security;
revoke all on public.torto_account_backups from public,anon,authenticated;
grant select on public.torto_account_backups to authenticated;
create policy "own backup only" on public.torto_account_backups for select to authenticated using ((select auth.uid())=user_id);
create function torto_social.capture_account_backup() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into public.torto_account_backups(user_id,backup_day,state)
 values(new.user_id,(now() at time zone 'UTC')::date,case when tg_op='UPDATE' then old.state else new.state end)
 on conflict(user_id,backup_day) do nothing;
 delete from public.torto_account_backups where user_id=new.user_id and backup_day<(now() at time zone 'UTC')::date-13;
 return new;
end $$;
revoke all on function torto_social.capture_account_backup() from public,anon,authenticated;
create trigger torto_daily_backup after insert or update on public.torto_account_state for each row execute function torto_social.capture_account_backup();

create table torto_social.challenges (
 id uuid primary key default gen_random_uuid(),
 sender uuid not null references auth.users(id) on delete cascade,
 recipient uuid not null references auth.users(id) on delete cascade,
 title text not null check(char_length(title) between 1 and 60),
 goal_minutes integer not null check(goal_minutes between 30 and 5040),
 status text not null default 'pending' check(status in ('pending','accepted','closed')),
 created_at timestamptz not null default now(),
 accepted_at timestamptz,
 check(sender<>recipient)
);
create index torto_challenge_sender on torto_social.challenges(sender,created_at desc);
create index torto_challenge_recipient on torto_social.challenges(recipient,created_at desc);
alter table torto_social.challenges enable row level security;
revoke all on torto_social.challenges from public,anon,authenticated;
create function torto_social.challenge_minutes(raw_state jsonb,start_at timestamptz,end_at timestamptz)
returns integer language sql stable set search_path='' as $$
 select least(10080, floor(coalesce(sum(least(active_ms,86400000)),0)/60000))::integer
 from (
  select case when (s->>'endedAt') ~ '^[0-9]{1,16}$' then (s->>'endedAt')::numeric end ended_ms,
         case when (s->>'activeMs') ~ '^[0-9]{1,12}(\.[0-9]+)?$' then (s->>'activeMs')::numeric end active_ms
  from jsonb_array_elements(case when jsonb_typeof(raw_state->'sessionHistory')='array' then raw_state->'sessionHistory' else '[]'::jsonb end) s
  where s->>'mode'='stopwatch' or (s->>'mode'='pomodoro' and s->>'phase'='focus')
 ) q where ended_ms>=extract(epoch from start_at)*1000 and ended_ms<=extract(epoch from end_at)*1000
$$;
revoke all on function torto_social.challenge_minutes(jsonb,timestamptz,timestamptz) from public,anon,authenticated;
create function torto_social.challenge_action(op text,payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare me uuid:=auth.uid(); peer uuid; cid uuid; goal integer; label text; c torto_social.challenges%rowtype; result jsonb:='[]'::jsonb; my_state jsonb; peer_state jsonb; disp text;
begin
 if me is null then raise exception 'Sign in required' using errcode='42501'; end if;
 if op='list' then
  select state into my_state from public.torto_account_state where user_id=me;
  for c in select ch.* from torto_social.challenges ch where (ch.sender=me or ch.recipient=me) and ch.status<>'closed'
  and exists(select 1 from torto_social.connections f where f.member_a=least(ch.sender,ch.recipient) and f.member_b=greatest(ch.sender,ch.recipient) and f.accepted=true)
  order by ch.created_at desc limit 30 loop
   peer:=case when c.sender=me then c.recipient else c.sender end;
   select state into peer_state from public.torto_account_state where user_id=peer;
   disp:=coalesce(nullif(left(peer_state->'profile'->>'name',60),''),'Torto friend');
   result:=result||jsonb_build_array(jsonb_build_object('id',c.id,'title',c.title,'peerName',disp,'direction',case when c.sender=me then 'sent' else 'received' end,'status',case when c.status='accepted' and now()>=c.accepted_at+interval '7 days' then 'finished' else c.status end,'goalMinutes',c.goal_minutes,'endsAt',c.accepted_at+interval '7 days','myMinutes',case when c.status='accepted' then torto_social.challenge_minutes(my_state,c.accepted_at,least(now(),c.accepted_at+interval '7 days')) else null end,'peerMinutes',case when c.status='accepted' then torto_social.challenge_minutes(peer_state,c.accepted_at,least(now(),c.accepted_at+interval '7 days')) else null end));
  end loop;
  return jsonb_build_object('challenges',result);
 elsif op='create' then
  if coalesce(payload->>'peer','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or coalesce(payload->>'goalMinutes','') !~ '^[0-9]{1,4}$' then return jsonb_build_object('error','Choose a friend and valid goal.'); end if;
  peer:=(payload->>'peer')::uuid; goal:=(payload->>'goalMinutes')::integer; label:=trim(coalesce(payload->>'title',''));
  if peer=me or goal not between 30 and 5040 or char_length(label) not between 1 and 60 then return jsonb_build_object('error','Invalid challenge details.'); end if;
  if not exists(select 1 from torto_social.connections f where f.member_a=least(me,peer) and f.member_b=greatest(me,peer) and f.accepted=true) then return jsonb_build_object('error','Only accepted friends can be invited.'); end if;
  perform pg_advisory_xact_lock(hashtextextended(least(me,peer)::text||greatest(me,peer)::text,0));
  if exists(select 1 from torto_social.challenges ch where least(ch.sender,ch.recipient)=least(me,peer) and greatest(ch.sender,ch.recipient)=greatest(me,peer) and (ch.status='pending' or (ch.status='accepted' and ch.accepted_at+interval '7 days'>now()))) then return jsonb_build_object('error','A challenge with this friend is already open.'); end if;
  if (select count(*) from torto_social.challenges ch where ch.sender=me and ch.created_at>now()-interval '1 day')>=10 then return jsonb_build_object('error','Daily invite limit reached.'); end if;
  insert into torto_social.challenges(sender,recipient,title,goal_minutes) values(me,peer,label,goal);
  return jsonb_build_object('ok',true);
 elsif op in ('accept','close') then
  if coalesce(payload->>'id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return jsonb_build_object('error','Invalid challenge.'); end if;
  cid:=(payload->>'id')::uuid;
  select * into c from torto_social.challenges where id=cid and (sender=me or recipient=me) for update;
  if not found then raise exception 'Challenge unavailable' using errcode='42501'; end if;
  if op='accept' then
   if c.recipient<>me or c.status<>'pending' or not exists(select 1 from torto_social.connections f where f.member_a=least(c.sender,c.recipient) and f.member_b=greatest(c.sender,c.recipient) and f.accepted=true) then return jsonb_build_object('error','This invitation is unavailable.'); end if;
   update torto_social.challenges set status='accepted',accepted_at=now() where id=cid;
  else update torto_social.challenges set status='closed' where id=cid; end if;
  return jsonb_build_object('ok',true);
 end if;
 return jsonb_build_object('error','Unknown action.');
end $$;
revoke all on function torto_social.challenge_action(text,jsonb) from public,anon,authenticated;
grant execute on function torto_social.challenge_action(text,jsonb) to authenticated;
create function public.torto_challenges(op text,payload jsonb default '{}'::jsonb) returns jsonb language sql set search_path='' as $$ select torto_social.challenge_action(op,payload) $$;
revoke all on function public.torto_challenges(text,jsonb) from public,anon,authenticated;
grant execute on function public.torto_challenges(text,jsonb) to authenticated;
