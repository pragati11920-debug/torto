create schema torto_social;
revoke all on schema torto_social from public, anon, authenticated;
grant usage on schema torto_social to authenticated;

create table torto_social.profiles (
 user_id uuid primary key references auth.users(id) on delete cascade,
 code text not null unique default upper(substr(replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-',''),1,24)),
 timezone text not null default 'UTC',
 share_focus boolean not null default false,
 share_todos boolean not null default false,
 share_habits boolean not null default false,
 request_day date not null default current_date,
 request_count integer not null default 0,
 check (code ~ '^[A-F0-9]{24}$')
);
create table torto_social.connections (
 member_a uuid not null references torto_social.profiles(user_id) on delete cascade,
 member_b uuid not null references torto_social.profiles(user_id) on delete cascade,
 requester uuid not null,
 accepted boolean not null default false,
 created_at timestamptz not null default now(),
 primary key(member_a,member_b),
 check (member_a < member_b),
 check (requester in (member_a,member_b))
);
create index torto_social_connections_member_b_idx on torto_social.connections(member_b);
alter table torto_social.profiles enable row level security;
alter table torto_social.connections enable row level security;
revoke all on all tables in schema torto_social from public, anon, authenticated;

create function torto_social.array_or_empty(v jsonb) returns jsonb language sql immutable security invoker set search_path='' as $$
 select case when jsonb_typeof(v)='array' then v else '[]'::jsonb end
$$;
revoke all on function torto_social.array_or_empty(jsonb) from public,anon,authenticated;

create function torto_social.action(op text, payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 me uuid := auth.uid();
 peer uuid;
 low_id uuid;
 high_id uuid;
 my_profile torto_social.profiles%rowtype;
 friend_profile torto_social.profiles%rowtype;
 code_input text;
 zone text;
 friend_day date;
 result jsonb;
 raw_state jsonb;
 rows_json jsonb;
 attempts integer;
begin
 if me is null or not exists(select 1 from auth.users where id=me) then
   raise exception 'Authentication required' using errcode='42501';
 end if;
 if op not in ('list','preferences','request','accept','remove','profile','rotate') then
   raise exception 'Unsupported action' using errcode='22023';
 end if;
 insert into torto_social.profiles(user_id) values(me) on conflict(user_id) do nothing;
 if op='list' then
   zone := payload->>'timezone';
   if zone is not null and length(zone)<=64 and exists(select 1 from pg_catalog.pg_timezone_names where name=zone) then
     update torto_social.profiles set timezone=zone where user_id=me and timezone<>zone;
   end if;
   select * into my_profile from torto_social.profiles where user_id=me;
   select coalesce(jsonb_agg(jsonb_build_object(
     'id',p.user_id,'name',coalesce(nullif(left(trim(s.state #>> '{profile,name}'),40),''),'Torto friend'),
     'status',case when c.accepted then 'friend' when c.requester=me then 'sent' else 'received' end
   ) order by c.created_at desc),'[]'::jsonb)
   into rows_json from torto_social.connections c
   join torto_social.profiles p on p.user_id=case when c.member_a=me then c.member_b else c.member_a end
   left join public.torto_account_state s on s.user_id=p.user_id
   where c.member_a=me or c.member_b=me;
   return jsonb_build_object('code',my_profile.code,'shareFocus',my_profile.share_focus,'shareTodos',my_profile.share_todos,'shareHabits',my_profile.share_habits,'connections',rows_json);
 elsif op='preferences' then
   if jsonb_typeof(payload->'focus') is distinct from 'boolean' or jsonb_typeof(payload->'todos') is distinct from 'boolean' or jsonb_typeof(payload->'habits') is distinct from 'boolean' then raise exception 'Invalid preferences' using errcode='22023'; end if;
   update torto_social.profiles set share_focus=(payload->>'focus')::boolean,share_todos=(payload->>'todos')::boolean,share_habits=(payload->>'habits')::boolean where user_id=me;
   return jsonb_build_object('ok',true);
 elsif op='rotate' then
   update torto_social.profiles set code=upper(substr(replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-',''),1,24)) where user_id=me returning code into code_input;
   return jsonb_build_object('ok',true,'code',code_input);
 elsif op='request' then
   update torto_social.profiles set request_count=case when request_day=current_date then request_count+1 else 1 end,request_day=current_date where user_id=me and (request_day<>current_date or request_count<30) returning request_count into attempts;
   if attempts is null then return jsonb_build_object('error','Daily request limit reached. Try again tomorrow.'); end if;
   code_input:=upper(regexp_replace(coalesce(payload->>'code',''),'[[:space:]-]','','g'));
   if code_input !~ '^[A-F0-9]{24}$' then return jsonb_build_object('error','Enter a valid friend code.'); end if;
   select user_id into peer from torto_social.profiles where code=code_input;
   if peer is null then return jsonb_build_object('error','No account found with that code.'); end if;
   if peer=me then return jsonb_build_object('error','That is your own code.'); end if;
   low_id:=least(me,peer); high_id:=greatest(me,peer);
   if exists(select 1 from torto_social.connections where member_a=low_id and member_b=high_id) then return jsonb_build_object('error','A friendship or request already exists.'); end if;
   if (select count(*) from torto_social.connections where member_a=me or member_b=me)>=100 or (select count(*) from torto_social.connections where member_a=peer or member_b=peer)>=100 then
     return jsonb_build_object('error','Connection limit reached.');
   end if;
   insert into torto_social.connections(member_a,member_b,requester) values(low_id,high_id,me) on conflict do nothing;
   return jsonb_build_object('ok',true);
 else
   if coalesce(payload->>'id','') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then return jsonb_build_object('error','Invalid connection.'); end if;
   peer:=(payload->>'id')::uuid;
   if peer=me then raise exception 'Invalid connection' using errcode='22023'; end if;
   low_id:=least(me,peer);high_id:=greatest(me,peer);
   if op='accept' then
     update torto_social.connections set accepted=true where member_a=low_id and member_b=high_id and requester=peer and not accepted;
     if not found then return jsonb_build_object('error','No incoming request.'); end if;
     return jsonb_build_object('ok',true);
   elsif op='remove' then
     delete from torto_social.connections where member_a=low_id and member_b=high_id;
     return jsonb_build_object('ok',true);
   end if;
   -- Only accepted friendships can receive a selective, read-only projection.
   if not exists(select 1 from torto_social.connections where member_a=low_id and member_b=high_id and accepted) then
     raise exception 'This profile is private' using errcode='42501';
   end if;
   select * into friend_profile from torto_social.profiles where user_id=peer;
   select state into raw_state from public.torto_account_state where user_id=peer;
   raw_state:=coalesce(raw_state,'{}'::jsonb);
   friend_day:=(now() at time zone friend_profile.timezone)::date;
   result:=jsonb_build_object('name',coalesce(nullif(left(trim(raw_state #>> '{profile,name}'),40),''),'Torto friend'),'date',friend_day::text);
   if friend_profile.share_focus then
     with dates as (select friend_day-n as day from generate_series(0,6) n),
     sessions as (
       select case when x->>'endedAt' ~ '^[0-9]{1,13}$' then (to_timestamp((x->>'endedAt')::double precision/1000) at time zone friend_profile.timezone)::date end as day,
       case when x->>'activeMs' ~ '^[0-9]{1,10}$' then least((x->>'activeMs')::bigint,86400000) else 0 end as ms
       from jsonb_array_elements(torto_social.array_or_empty(raw_state->'sessionHistory')) x
       where x->>'mode'='stopwatch' or (x->>'mode'='pomodoro' and x->>'phase'='focus')
     ),
     daily as (select d.day,coalesce(sum(s.ms),0) as ms,count(s.day) filter(where s.ms>0) as sessions from dates d left join sessions s on s.day=d.day group by d.day)
     select jsonb_build_object('minutes',round(sum(ms)/60000.0),'sessions',sum(sessions),'days',jsonb_agg(jsonb_build_object('date',day::text,'minutes',round(ms/60000.0)) order by day)) into rows_json from daily;
     result:=result||jsonb_build_object('focus',rows_json);
   end if;
   if friend_profile.share_todos then
     select coalesce(jsonb_agg(jsonb_build_object('text',left(x->>'text',160),'from',case when x->>'time' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then x->>'time' else '' end,'to',case when x->>'endTime' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then x->>'endTime' else '' end,'done',x->'done'='true'::jsonb) order by n),'[]'::jsonb)
       into rows_json from (select x,n from jsonb_array_elements(torto_social.array_or_empty(raw_state->'todos')) with ordinality as t(x,n) where x->>'date'=friend_day::text and jsonb_typeof(x->'text')='string' limit 200) q;
     result:=result||jsonb_build_object('todos',rows_json);
   end if;
   if friend_profile.share_habits then
     with dates as (select friend_day-n as day from generate_series(0,111) n),
     habits as (select x from jsonb_array_elements(torto_social.array_or_empty(raw_state->'habits')) x where x->>'start' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' limit 100),
     daily as (select d.day,count(h.x) as eligible,count(h.x) filter(where torto_social.array_or_empty(h.x->'checks') ? d.day::text) as done
       from dates d left join habits h on h.x->>'start'<=d.day::text group by d.day)
     select jsonb_build_object('checks',sum(done),'days',jsonb_agg(jsonb_build_object('date',day::text,'done',done,'eligible',eligible) order by day)) into rows_json from daily;
     result:=result||jsonb_build_object('habits',rows_json);
   end if;
   return result;
 end if;
end;
$$;
revoke all on function torto_social.action(text,jsonb) from public,anon,authenticated;
grant execute on function torto_social.action(text,jsonb) to authenticated;
create function public.torto_friends(op text,payload jsonb default '{}'::jsonb) returns jsonb
 language sql security invoker set search_path='' as $$ select torto_social.action(op,payload) $$;
revoke all on function public.torto_friends(text,jsonb) from public,anon,authenticated;
grant execute on function public.torto_friends(text,jsonb) to authenticated;
notify pgrst, 'reload schema';