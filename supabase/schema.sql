-- Nada (ندى) database schema for Supabase (Postgres).
-- Run once in a new Supabase project (SQL editor). Everything public goes through
-- row-level security or SECURITY DEFINER functions; no table is writable directly
-- except adding reports and water points.

create extension if not exists pgcrypto;

-------------------------------------------------------------------------------
-- 1. Public map: pollution reports and community water points
-------------------------------------------------------------------------------
create table public.reports (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  cat text not null check (cat in ('dump','smoke','dustsite','sea','leak','fish','well','beach','wildlife','burn')),
  descr text not null default '' check (char_length(descr) <= 500),
  lat double precision not null check (lat between 22 and 26.6),
  lon double precision not null check (lon between 51 and 56.9),
  photo text check (photo is null or (photo like 'data:image/jpeg;base64,%' and char_length(photo) <= 120000)),
  status text not null default 'sent' check (status in ('sent','seen','fixed','cleared')),
  reporter uuid,
  after_photo text check (after_photo is null or (after_photo like 'data:image/jpeg;base64,%' and char_length(after_photo) <= 120000)),
  cleared_by uuid,
  cleared_at timestamptz
);
create table public.water_points (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  name text not null default '' check (char_length(name) <= 80),
  lat double precision not null check (lat between 22 and 26.6),
  lon double precision not null check (lon between 51 and 56.9),
  adder uuid
);
create index reports_created_idx on public.reports (created_at desc);
create index water_points_created_idx on public.water_points (created_at desc);
alter table public.reports enable row level security;
alter table public.water_points enable row level security;
create policy "anyone can read reports" on public.reports for select to anon, authenticated using (true);
create policy "anyone can add a report" on public.reports for insert to anon, authenticated with check (status = 'sent');
create policy "anyone can read water points" on public.water_points for select to anon, authenticated using (true);
create policy "anyone can add a water point" on public.water_points for insert to anon, authenticated with check (true);
revoke all on public.reports, public.water_points from anon, authenticated;
grant select, insert on public.reports, public.water_points to anon, authenticated;

-- flood guard: at most 30 new rows a minute per table
create or replace function public.nada_flood_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  execute format('select count(*) from public.%I where created_at > now() - interval ''1 minute''', TG_TABLE_NAME) into n;
  if n >= 30 then raise exception 'Too many new entries right now, try again in a minute'; end if;
  new.created_at := now();
  return new;
end $$;
revoke all on function public.nada_flood_guard() from public, anon, authenticated;
create trigger reports_flood before insert on public.reports for each row execute function public.nada_flood_guard();
create trigger water_points_flood before insert on public.water_points for each row execute function public.nada_flood_guard();

-------------------------------------------------------------------------------
-- 2. Farmers, plots and the daily WhatsApp watering message
-------------------------------------------------------------------------------
create table public.farmers (
  id uuid primary key default gen_random_uuid(),
  token uuid not null unique default gen_random_uuid(),
  created_at timestamptz not null default now(),
  phone text not null check (phone ~ '^\+[1-9][0-9]{7,14}$'),
  name text not null default '' check (char_length(name) <= 60),
  lang text not null default 'ar' check (lang in ('ar','en')),
  send_hour int not null default 6 check (send_hour between 0 and 23),
  active boolean not null default true
);
create table public.plots (
  id uuid primary key default gen_random_uuid(),
  farmer_id uuid not null references public.farmers(id) on delete cascade,
  farm_name text not null default '' check (char_length(farm_name) <= 60),
  plot_name text not null default '' check (char_length(plot_name) <= 60),
  lat double precision not null check (lat between 22 and 26.6),
  lon double precision not null check (lon between 51 and 56.9),
  crop text not null check (crop in ('palm','tree','veg','lawn')),
  qty numeric not null check (qty > 0 and qty < 1000000),
  method text not null check (method in ('drip','sprinkler','hose')),
  mode text not null default 'flow' check (mode in ('flow','time')),
  flow numeric check (flow is null or (flow > 0 and flow < 100000)),
  summer_min numeric check (summer_min is null or (summer_min > 0 and summer_min < 1440)),
  save_p int not null default 0 check (save_p between 0 and 50),
  sort int not null default 0
);
create index plots_farmer_idx on public.plots(farmer_id);
create table public.outbox (
  id bigserial primary key,
  farmer_id uuid not null references public.farmers(id) on delete cascade,
  created_at timestamptz not null default now(),
  day date not null default ((now() at time zone 'Asia/Dubai')::date),
  body text not null,
  status text not null check (status in ('sent','preview','failed')),
  detail text,
  kind text not null default 'daily' check (kind in ('daily','test'))
);
create index outbox_farmer_day_idx on public.outbox(farmer_id, day);
alter table public.farmers enable row level security;
alter table public.plots enable row level security;
alter table public.outbox enable row level security;
revoke all on public.farmers, public.plots, public.outbox from anon, authenticated;

create or replace function public.nada_register(p_phone text, p_name text, p_lang text, p_hour int)
returns uuid language plpgsql security definer set search_path = public as $$
declare n int; tok uuid;
begin
  select count(*) into n from farmers where created_at > now() - interval '1 minute';
  if n >= 20 then raise exception 'Too many sign-ups right now, try again in a minute'; end if;
  insert into farmers(phone, name, lang, send_hour) values (p_phone, coalesce(p_name,''), coalesce(p_lang,'ar'), coalesce(p_hour,6))
  returning token into tok;
  return tok;
end $$;

create or replace function public.nada_save(p_token uuid, p_name text, p_lang text, p_hour int, p_active boolean, p_plots jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare fid uuid; p jsonb; i int := 0;
begin
  select id into fid from farmers where token = p_token;
  if fid is null then raise exception 'Unknown registration'; end if;
  if jsonb_array_length(coalesce(p_plots,'[]'::jsonb)) > 50 then raise exception 'Too many plots'; end if;
  update farmers set name = coalesce(p_name, name), lang = coalesce(p_lang, lang), send_hour = coalesce(p_hour, send_hour), active = coalesce(p_active, active) where id = fid;
  delete from plots where farmer_id = fid;
  for p in select * from jsonb_array_elements(coalesce(p_plots,'[]'::jsonb)) loop
    insert into plots(farmer_id, farm_name, plot_name, lat, lon, crop, qty, method, mode, flow, summer_min, save_p, sort)
    values (fid, left(coalesce(p->>'farm',''),60), left(coalesce(p->>'plot',''),60), (p->>'lat')::float8, (p->>'lon')::float8,
            p->>'crop', (p->>'qty')::numeric, p->>'method', coalesce(p->>'mode','flow'), nullif(p->>'flow','')::numeric,
            nullif(p->>'summer_min','')::numeric, coalesce((p->>'save_p')::int,0), i);
    i := i + 1;
  end loop;
end $$;

create or replace function public.nada_get(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare f farmers; r jsonb;
begin
  select * into f from farmers where token = p_token;
  if f.id is null then return null; end if;
  select jsonb_build_object(
    'phone', f.phone, 'name', f.name, 'lang', f.lang, 'send_hour', f.send_hour, 'active', f.active,
    'messages', coalesce((select jsonb_agg(jsonb_build_object('at', o.created_at, 'body', o.body, 'status', o.status) order by o.created_at desc)
                          from (select * from outbox where farmer_id = f.id order by created_at desc limit 7) o), '[]'::jsonb)
  ) into r;
  return r;
end $$;

create or replace function public.nada_forget(p_token uuid)
returns void language sql security definer set search_path = public as $$
  delete from farmers where token = p_token;
$$;

revoke all on function public.nada_register(text,text,text,int), public.nada_save(uuid,text,text,int,boolean,jsonb), public.nada_get(uuid), public.nada_forget(uuid) from public;
grant execute on function public.nada_register(text,text,text,int), public.nada_save(uuid,text,text,int,boolean,jsonb), public.nada_get(uuid), public.nada_forget(uuid) to anon, authenticated;

-- hourly job that sends the daily message (replace <PROJECT_REF> and <ANON_KEY>)
-- create extension if not exists pg_cron; create extension if not exists pg_net;
-- select cron.schedule('nada-daily-hourly', '1 * * * *', $$
--   select net.http_post(url := 'https://<PROJECT_REF>.supabase.co/functions/v1/nada-daily',
--     headers := jsonb_build_object('Content-Type','application/json','Authorization','Bearer <ANON_KEY>'),
--     body := '{}'::jsonb, timeout_milliseconds := 30000);
-- $$);

-------------------------------------------------------------------------------
-- 3. Green points, clean-ups, leaderboard
-------------------------------------------------------------------------------
create table public.players(
  id uuid primary key default gen_random_uuid(),
  token uuid unique not null default gen_random_uuid(),
  nick text not null default '' check (char_length(nick) <= 24),
  created_at timestamptz not null default now());
alter table public.players enable row level security;
alter table public.reports add foreign key (reporter) references public.players(id);
alter table public.reports add foreign key (cleared_by) references public.players(id);
alter table public.water_points add foreign key (adder) references public.players(id);

create table public.confirms(
  report_id uuid references public.reports(id) on delete cascade,
  player uuid references public.players(id),
  still boolean not null,
  created_at timestamptz not null default now(),
  primary key(report_id, player));
alter table public.confirms enable row level security;
create policy "anyone can read confirms" on public.confirms for select to anon, authenticated using (true);

create table public.points_log(
  id bigserial primary key,
  player uuid not null references public.players(id),
  kind text not null,
  pts int not null,
  ref uuid,
  qty numeric,
  created_at timestamptz not null default now());
alter table public.points_log enable row level security;
create index points_log_player on public.points_log(player, created_at);

-- award points with a daily cap of 100 per player (UAE day)
create or replace function public.nada_award(p_player uuid, p_kind text, p_pts int, p_ref uuid)
returns int language plpgsql security definer set search_path=public as $$
declare today int; give int;
begin
  select coalesce(sum(pts),0) into today from points_log
   where player=p_player and (created_at at time zone 'Asia/Dubai')::date=(now() at time zone 'Asia/Dubai')::date;
  give := greatest(0, least(p_pts, 100-today));
  if give>0 then insert into points_log(player,kind,pts,ref) values(p_player,p_kind,give,p_ref); end if;
  return give;
end $$;
revoke all on function public.nada_award(uuid,text,int,uuid) from public, anon, authenticated;

create or replace function public.nada_pid(p_token uuid) returns uuid
language sql security definer set search_path=public stable as $$ select id from players where token=p_token $$;
revoke all on function public.nada_pid(uuid) from public, anon, authenticated;

create or replace function public.nada_join(p_nick text)
returns json language plpgsql security definer set search_path=public as $$
declare r players;
begin
  insert into players(nick) values(left(coalesce(trim(p_nick),''),24)) returning * into r;
  return json_build_object('id',r.id,'token',r.token);
end $$;

create or replace function public.nada_nick(p_token uuid, p_nick text)
returns void language sql security definer set search_path=public as $$
  update players set nick=left(coalesce(trim(p_nick),''),24) where token=p_token $$;

-- report pollution; with before AND after photos it counts as reported + cleared (double points)
create or replace function public.nada_report(p_token uuid, p_cat text, p_descr text, p_lat float8, p_lon float8, p_photo text, p_after text)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); rid uuid; pts int := 0; self boolean;
begin
  if pid is null then raise exception 'unknown player'; end if;
  self := p_photo is not null and p_after is not null;
  insert into reports(cat,descr,lat,lon,photo,status,reporter,after_photo,cleared_by,cleared_at)
  values(p_cat,left(coalesce(p_descr,''),500),p_lat,p_lon,p_photo,
         case when self then 'cleared' else 'sent' end, pid,
         case when self then p_after end, case when self then pid end, case when self then now() end)
  returning id into rid;
  pts := nada_award(pid,'report',10,rid);
  if self then pts := pts + nada_award(pid,'self_clear',10,rid); end if;
  return json_build_object('id',rid,'pts',pts,'status',case when self then 'cleared' else 'sent' end);
end $$;

create or replace function public.nada_clear(p_token uuid, p_id uuid, p_after text)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); r reports; pts int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  if p_after is null then raise exception 'after photo needed'; end if;
  select * into r from reports where id=p_id for update;
  if r.id is null then raise exception 'no report'; end if;
  if r.status in ('cleared','fixed') then return json_build_object('pts',0,'already',true); end if;
  update reports set status='cleared', after_photo=p_after, cleared_by=pid, cleared_at=now() where id=p_id;
  if r.reporter=pid then pts := nada_award(pid,'self_clear',10,p_id);
  else pts := nada_award(pid,'clear',15,p_id); end if;
  return json_build_object('pts',pts);
end $$;

create or replace function public.nada_confirm(p_token uuid, p_id uuid, p_still boolean)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); r reports; pts int := 0;
begin
  if pid is null then raise exception 'unknown player'; end if;
  select * into r from reports where id=p_id;
  if r.id is null then raise exception 'no report'; end if;
  if r.reporter=pid or r.cleared_by=pid then return json_build_object('pts',0,'own',true); end if;
  insert into confirms(report_id,player,still) values(p_id,pid,p_still) on conflict do nothing;
  if found then pts := nada_award(pid,'confirm',2,p_id); end if;
  return json_build_object('pts',pts);
end $$;

create or replace function public.nada_water_point(p_token uuid, p_name text, p_lat float8, p_lon float8)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); wid uuid; pts int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  insert into water_points(name,lat,lon,adder) values(left(coalesce(p_name,''),120),p_lat,p_lon,pid) returning id into wid;
  pts := nada_award(pid,'water_point',5,wid);
  return json_build_object('id',wid,'pts',pts);
end $$;

-- 1 point per 10 litres saved (max 30 per call); litres are also logged for the impact numbers
create or replace function public.nada_saved(p_token uuid, p_litres numeric)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); pts int; l numeric := least(greatest(coalesce(p_litres,0),0),50000);
begin
  if pid is null then raise exception 'unknown player'; end if;
  pts := nada_award(pid,'water_saved',least(30,floor(l/10))::int,null);
  insert into points_log(player,kind,pts,qty) values(pid,'saved_litres',0,l);
  return json_build_object('pts',pts);
end $$;

create or replace function public.nada_me(p_token uuid)
returns json language plpgsql security definer set search_path=public stable as $$
declare pid uuid := nada_pid(p_token); res json; m0 timestamptz := date_trunc('month', now() at time zone 'Asia/Dubai') at time zone 'Asia/Dubai';
begin
  if pid is null then return null; end if;
  with mon as (select player, sum(pts) s from points_log where created_at>=m0 group by player)
  select json_build_object(
    'total',(select coalesce(sum(pts),0) from points_log where player=pid),
    'month',coalesce((select s from mon where player=pid),0),
    'rank',(select case when not exists(select 1 from mon where player=pid) then null else 1+count(*) end from mon where s>(select s from mon where player=pid)),
    'reports',(select count(*) from reports where reporter=pid),
    'cleanups',(select count(*) from reports where cleared_by=pid),
    'selfclean',(select count(*) from reports where reporter=pid and cleared_by=pid),
    'coast',(select count(*) from reports where reporter=pid and cat in ('sea','fish')),
    'confirms',(select count(*) from confirms where player=pid),
    'points_added',(select count(*) from water_points where adder=pid)) into res;
  return res;
end $$;

create or replace function public.nada_board()
returns table(nick text, pts bigint, me_id uuid) language sql security definer set search_path=public stable as $$
  select coalesce(nullif(p.nick,''),'Nada friend'), sum(l.pts), null::uuid
  from points_log l join players p on p.id=l.player
  where l.created_at >= date_trunc('month', now() at time zone 'Asia/Dubai') at time zone 'Asia/Dubai'
  group by p.id, p.nick order by 2 desc limit 10 $$;

-------------------------------------------------------------------------------
-- 4. Proof of impact: palm waste not burned, well salinity, leaks, tester feedback
-------------------------------------------------------------------------------
create table public.waste_logs(
  id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(),
  player uuid references public.players(id), method text not null check (method in ('pickup','compost','mulch','dropoff')),
  loads int not null check (loads between 1 and 20), photo text check (photo is null or (photo like 'data:image/jpeg;base64,%' and char_length(photo)<=120000)));
create table public.well_readings(
  id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(),
  player uuid references public.players(id), lat float8, lon float8, ec numeric not null check (ec>0 and ec<100));
create table public.leak_logs(
  id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(),
  player uuid references public.players(id), rate_lph numeric not null check (rate_lph>=0 and rate_lph<100000), fixed boolean not null default false, stopped_lpd numeric);
create table public.feedback(
  id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(),
  role text check (role in ('farmer','worker','resident','visitor','other')), useful int check (useful between 1 and 5),
  changed boolean, comment text check (char_length(comment)<=600), place text check (char_length(place)<=40));
alter table public.waste_logs enable row level security;
alter table public.well_readings enable row level security;
alter table public.leak_logs enable row level security;
alter table public.feedback enable row level security;

create or replace function public.nada_waste(p_token uuid, p_method text, p_loads int, p_photo text)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); wid uuid; pts int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  insert into waste_logs(player,method,loads,photo) values(pid,p_method,p_loads,p_photo) returning id into wid;
  pts := nada_award(pid,'waste',10,wid);
  return json_build_object('id',wid,'pts',pts);
end $$;

-- location is rounded to ~1 km before it is stored
create or replace function public.nada_salt(p_token uuid, p_ec numeric, p_lat float8, p_lon float8)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); pts int := 0; recent int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  select count(*) into recent from well_readings where player=pid and created_at > now()-interval '7 days';
  insert into well_readings(player,lat,lon,ec) values(pid, round(p_lat::numeric,2)::float8, round(p_lon::numeric,2)::float8, p_ec);
  if recent=0 then pts := nada_award(pid,'salt_check',5,null); end if;
  return json_build_object('pts',pts);
end $$;

create or replace function public.nada_leak(p_token uuid, p_rate numeric, p_fixed boolean, p_stopped numeric)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); pts int := 0; recent int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  select count(*) into recent from leak_logs where player=pid and not fixed and created_at > now()-interval '1 day';
  insert into leak_logs(player,rate_lph,fixed,stopped_lpd) values(pid,p_rate,coalesce(p_fixed,false),case when p_fixed then least(p_stopped,100000) end);
  if p_fixed then pts := nada_award(pid,'leak_fixed',20,null);
  elsif recent=0 then pts := nada_award(pid,'leak_check',5,null); end if;
  return json_build_object('pts',pts);
end $$;

create or replace function public.nada_feedback(p_role text, p_useful int, p_changed boolean, p_comment text, p_place text)
returns void language sql security definer set search_path=public as $$
  insert into feedback(role,useful,changed,comment,place) values(p_role,p_useful,p_changed,left(coalesce(p_comment,''),600),left(coalesce(p_place,''),40)) $$;

-- public impact numbers shown in the app
create or replace function public.nada_stats()
returns json language sql security definer set search_path=public stable as $$
  select json_build_object(
    'people',(select count(*) from players)+(select count(*) from farmers),
    'farmers',(select count(*) from farmers),
    'litres',(select coalesce(sum(qty),0) from points_log where kind='saved_litres'),
    'leaks_found',(select count(*) from leak_logs where rate_lph>0 and not fixed),
    'leaks_fixed',(select count(*) from leak_logs where fixed),
    'leak_lpd',(select coalesce(sum(stopped_lpd),0) from leak_logs where fixed),
    'reports',(select count(*) from reports),
    'cleared',(select count(*) from reports where status in ('cleared','fixed')),
    'waste_loads',(select coalesce(sum(loads),0) from waste_logs),
    'wells',(select count(*) from well_readings),
    'feedback',(select count(*) from feedback),
    'useful',(select round(avg(useful),1) from feedback),
    'changed',(select count(*) from feedback where changed)) $$;

grant execute on function public.nada_join(text), public.nada_nick(uuid,text), public.nada_report(uuid,text,text,float8,float8,text,text),
  public.nada_clear(uuid,uuid,text), public.nada_confirm(uuid,uuid,boolean), public.nada_water_point(uuid,text,float8,float8),
  public.nada_saved(uuid,numeric), public.nada_me(uuid), public.nada_board(),
  public.nada_waste(uuid,text,int,text), public.nada_salt(uuid,numeric,float8,float8),
  public.nada_leak(uuid,numeric,boolean,numeric), public.nada_feedback(text,int,boolean,text,text), public.nada_stats() to anon, authenticated;

-------------------------------------------------------------------------------
-- 5. Automatic drip valves (ESP32 box or valve-sim.html)
-------------------------------------------------------------------------------
create table public.devices(
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  owner uuid not null references public.players(id) on delete cascade,
  key uuid unique not null default gen_random_uuid(),
  pair_code text unique,
  pair_until timestamptz,
  name text not null default '' check (char_length(name)<=40),
  lat float8 not null check (lat between 22 and 26.6),
  lon float8 not null check (lon between 51 and 56.9),
  crop text not null check (crop in ('palm','tree','veg','lawn')),
  qty numeric not null check (qty>0 and qty<1000000),
  method text not null default 'drip' check (method in ('drip','sprinkler','hose')),
  flow_lpm numeric not null check (flow_lpm>0 and flow_lpm<10000),
  usual_min numeric check (usual_min is null or (usual_min>0 and usual_min<600)),
  start_hour int not null default 5 check (start_hour between 0 and 23),
  ec numeric check (ec is null or (ec>0 and ec<100)),
  mode text not null default 'auto' check (mode in ('auto','off')),
  skip_date date,
  cmd text check (cmd in ('open','close')),
  cmd_min int check (cmd_min between 1 and 180),
  cmd_at timestamptz,
  state text not null default 'closed' check (state in ('open','closed')),
  last_seen timestamptz,
  fw text,
  plan_min numeric, plan_l numeric, plan_day date);
alter table public.devices enable row level security;

create table public.device_runs(
  id bigserial primary key,
  device uuid not null references public.devices(id) on delete cascade,
  created_at timestamptz not null default now(),
  minutes numeric not null check (minutes>=0 and minutes<=180),
  litres numeric check (litres is null or (litres>=0 and litres<1000000)),
  planned_l numeric, baseline_l numeric, saved_l numeric,
  source text not null check (source in ('auto','manual')));
alter table public.device_runs enable row level security;
create index device_runs_dev on public.device_runs(device, created_at desc);

create or replace function public.nada_code() returns text language sql volatile set search_path=public as $$
  select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789', 1+floor(random()*31)::int, 1),'') from generate_series(1,6) $$;
revoke all on function public.nada_code() from public, anon, authenticated;

-- app side: create a valve and get a 6-letter pairing code
create or replace function public.nada_dev_add(p_token uuid, p_cfg jsonb)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); d devices; code text; n int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  select count(*) into n from devices where owner=pid; if n>=10 then raise exception 'Up to 10 valves'; end if;
  loop code := nada_code(); exit when not exists(select 1 from devices where pair_code=code); end loop;
  insert into devices(owner,pair_code,pair_until,name,lat,lon,crop,qty,method,flow_lpm,usual_min,start_hour,ec)
  values(pid,code,now()+interval '24 hours',left(coalesce(p_cfg->>'name',''),40),(p_cfg->>'lat')::float8,(p_cfg->>'lon')::float8,
    p_cfg->>'crop',(p_cfg->>'qty')::numeric,coalesce(p_cfg->>'method','drip'),(p_cfg->>'flow_lpm')::numeric,
    nullif(p_cfg->>'usual_min','')::numeric,coalesce((p_cfg->>'start_hour')::int,5),nullif(p_cfg->>'ec','')::numeric)
  returning * into d;
  return json_build_object('id',d.id,'pair_code',d.pair_code);
end $$;

create or replace function public.nada_dev_update(p_token uuid, p_id uuid, p_cfg jsonb)
returns void language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token);
begin
  update devices set
    name=coalesce(left(p_cfg->>'name',40),name), crop=coalesce(p_cfg->>'crop',crop), qty=coalesce((p_cfg->>'qty')::numeric,qty),
    method=coalesce(p_cfg->>'method',method), flow_lpm=coalesce((p_cfg->>'flow_lpm')::numeric,flow_lpm),
    usual_min=case when p_cfg ? 'usual_min' then nullif(p_cfg->>'usual_min','')::numeric else usual_min end,
    start_hour=coalesce((p_cfg->>'start_hour')::int,start_hour),
    ec=case when p_cfg ? 'ec' then nullif(p_cfg->>'ec','')::numeric else ec end
  where id=p_id and owner=pid;
end $$;

create or replace function public.nada_dev_list(p_token uuid)
returns json language sql security definer set search_path=public stable as $$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.usual_min,d.start_hour,d.ec,d.mode,
      d.skip_date=(now() at time zone 'Asia/Dubai')::date as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs
    from devices d where d.owner=nada_pid(p_token)) x $$;

create or replace function public.nada_dev_cmd(p_token uuid, p_id uuid, p_cmd text, p_min int)
returns void language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token);
begin
  if p_cmd='open' then update devices set cmd='open',cmd_min=least(180,greatest(1,coalesce(p_min,10))),cmd_at=now() where id=p_id and owner=pid;
  elsif p_cmd='close' then update devices set cmd='close',cmd_min=null,cmd_at=now() where id=p_id and owner=pid;
  elsif p_cmd='skip' then update devices set skip_date=(now() at time zone 'Asia/Dubai')::date where id=p_id and owner=pid;
  elsif p_cmd='unskip' then update devices set skip_date=null where id=p_id and owner=pid;
  elsif p_cmd in ('auto','off') then update devices set mode=p_cmd where id=p_id and owner=pid;
  elsif p_cmd='newcode' then update devices set pair_code=nada_code(),pair_until=now()+interval '24 hours',key=gen_random_uuid(),last_seen=null where id=p_id and owner=pid;
  elsif p_cmd='delete' then delete from devices where id=p_id and owner=pid;
  else raise exception 'bad command'; end if;
end $$;

-- device side: pair once, then sync every 30 s and report each watering
create or replace function public.nada_dev_pair(p_code text)
returns json language plpgsql security definer set search_path=public as $$
declare d devices;
begin
  update devices set pair_code=null, pair_until=null, last_seen=now()
   where pair_code=upper(trim(p_code)) and pair_until>now() returning * into d;
  if d.id is null then raise exception 'Pairing code not found or expired'; end if;
  return json_build_object('key',d.key,'name',d.name);
end $$;

create or replace function public.nada_dev_sync(p_key uuid, p_state text, p_fw text, p_plan_min numeric, p_plan_l numeric)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; today date := (now() at time zone 'Asia/Dubai')::date; c text; cm int;
begin
  select * into d from devices where key=p_key for update;
  if d.id is null then raise exception 'unknown device'; end if;
  c := case when d.cmd_at > now()-interval '10 minutes' then d.cmd end; cm := d.cmd_min;
  update devices set last_seen=now(), state=coalesce(nullif(p_state,''),state), fw=left(coalesce(p_fw,fw),20),
    plan_min=coalesce(p_plan_min,plan_min), plan_l=coalesce(p_plan_l,plan_l),
    plan_day=case when p_plan_min is not null then today else plan_day end,
    cmd=null, cmd_min=null, cmd_at=null where id=d.id;
  return json_build_object('name',d.name,'lat',d.lat,'lon',d.lon,'crop',d.crop,'qty',d.qty,'method',d.method,
    'flow_lpm',d.flow_lpm,'usual_min',d.usual_min,'start_hour',d.start_hour,'ec',d.ec,'mode',d.mode,
    'skip_today',coalesce(d.skip_date=today,false),'cmd',c,'cmd_min',cm,'server_time',now());
end $$;

create or replace function public.nada_dev_run(p_key uuid, p_minutes numeric, p_litres numeric, p_planned_l numeric, p_source text)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; n int; base numeric; used numeric; saved numeric := 0; pts int := 0;
begin
  select * into d from devices where key=p_key;
  if d.id is null then raise exception 'unknown device'; end if;
  select count(*) into n from device_runs where device=d.id and created_at>now()-interval '1 day';
  if n>=12 then raise exception 'Too many runs today'; end if;
  used := coalesce(p_litres, least(p_minutes,180)*d.flow_lpm);
  if p_source='auto' and d.usual_min is not null then
    base := d.usual_min*d.flow_lpm;
    saved := greatest(0, base-used);
  end if;
  insert into device_runs(device,minutes,litres,planned_l,baseline_l,saved_l,source)
  values(d.id,least(greatest(p_minutes,0),180),used,p_planned_l,base,saved,p_source);
  if saved>0 then
    insert into points_log(player,kind,pts,qty) values(d.owner,'saved_litres',0,saved);
    pts := nada_award(d.owner,'water_saved',least(30,floor(saved/10))::int,null);
  end if;
  return json_build_object('saved_l',saved,'pts',pts);
end $$;

-- impact numbers now include automatic valve runs
create or replace function public.nada_stats()
returns json language sql security definer set search_path=public stable as $$
  select json_build_object(
    'people',(select count(*) from players)+(select count(*) from farmers),
    'farmers',(select count(*) from farmers),
    'litres',(select coalesce(sum(qty),0) from points_log where kind='saved_litres'),
    'leaks_found',(select count(*) from leak_logs where rate_lph>0 and not fixed),
    'leaks_fixed',(select count(*) from leak_logs where fixed),
    'leak_lpd',(select coalesce(sum(stopped_lpd),0) from leak_logs where fixed),
    'reports',(select count(*) from reports),
    'cleared',(select count(*) from reports where status in ('cleared','fixed')),
    'waste_loads',(select coalesce(sum(loads),0) from waste_logs),
    'wells',(select count(*) from well_readings),
    'valves',(select count(*) from devices where last_seen is not null),
    'auto_runs',(select count(*) from device_runs where source='auto'),
    'feedback',(select count(*) from feedback),
    'useful',(select round(avg(useful),1) from feedback),
    'changed',(select count(*) from feedback where changed)) $$;

grant execute on function public.nada_dev_add(uuid,jsonb), public.nada_dev_update(uuid,uuid,jsonb), public.nada_dev_list(uuid),
  public.nada_dev_cmd(uuid,uuid,text,int), public.nada_dev_pair(text), public.nada_dev_sync(uuid,text,text,numeric,numeric),
  public.nada_dev_run(uuid,numeric,numeric,numeric,text) to anon, authenticated;

-------------------------------------------------------------------------------
-- 6. Server-controlled valves: Nada calculates and commands, the box executes
--    (edge function nada-valves runs every 5 minutes)
-------------------------------------------------------------------------------
alter table public.devices
  add column if not exists cmd_src text check (cmd_src in ('auto','manual')),
  add column if not exists cmd_litres numeric,
  add column if not exists auto_day date,
  add column if not exists auto_note text,
  add column if not exists plan_et0 numeric,
  add column if not exists plan_rain numeric,
  add column if not exists plan_at timestamptz;

create or replace function public.nada_dev_sync(p_key uuid, p_state text, p_fw text, p_plan_min numeric, p_plan_l numeric)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; today date := (now() at time zone 'Asia/Dubai')::date; c text; cm int; cl numeric; cs text; ttl interval;
begin
  select * into d from devices where key=p_key for update;
  if d.id is null then raise exception 'unknown device'; end if;
  -- an automatic command stays valid for the 3-hour watering window, a manual one for 10 minutes
  ttl := case when d.cmd_src='auto' then interval '3 hours' else interval '10 minutes' end;
  if d.cmd is not null and d.cmd_at > now() - ttl then
    c := d.cmd; cm := d.cmd_min; cl := d.cmd_litres; cs := coalesce(d.cmd_src,'manual');
  end if;
  update devices set last_seen=now(), state=coalesce(nullif(p_state,''),state), fw=left(coalesce(p_fw,fw),20),
    cmd=null, cmd_min=null, cmd_at=null, cmd_litres=null, cmd_src=null where id=d.id;
  return json_build_object('name',d.name,'lat',d.lat,'lon',d.lon,'crop',d.crop,'qty',d.qty,'method',d.method,
    'flow_lpm',d.flow_lpm,'usual_min',d.usual_min,'start_hour',d.start_hour,'ec',d.ec,'mode',d.mode,
    'skip_today',coalesce(d.skip_date=today,false),
    'plan_day',d.plan_day,'plan_min',d.plan_min,'plan_l',d.plan_l,'auto_done',coalesce(d.auto_day=today,false),
    'cmd',c,'cmd_min',cm,'cmd_litres',cl,'cmd_src',cs,'server_time',now());
end $$;

create or replace function public.nada_dev_cmd(p_token uuid, p_id uuid, p_cmd text, p_min int)
returns void language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); d devices; today date := (now() at time zone 'Asia/Dubai')::date;
begin
  select * into d from devices where id=p_id and owner=pid for update;
  if d.id is null then raise exception 'unknown valve'; end if;
  if p_cmd='open' then update devices set cmd='open',cmd_min=least(180,greatest(1,coalesce(p_min,10))),cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='water' then
    if d.plan_day is distinct from today or d.plan_min is null then raise exception 'No plan for today yet'; end if;
    if d.auto_day=today then raise exception 'Already watered today'; end if;
    update devices set cmd='open',cmd_min=least(180,greatest(1,ceil(d.plan_min)))::int,cmd_litres=d.plan_l,cmd_src='auto',cmd_at=now(),
      auto_day=today,auto_note='Watered on request' where id=d.id;
  elsif p_cmd='close' then update devices set cmd='close',cmd_min=null,cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='skip' then update devices set skip_date=today where id=d.id;
  elsif p_cmd='unskip' then update devices set skip_date=null where id=d.id;
  elsif p_cmd in ('auto','off') then update devices set mode=p_cmd where id=d.id;
  elsif p_cmd='newcode' then update devices set pair_code=nada_code(),pair_until=now()+interval '24 hours',key=gen_random_uuid(),last_seen=null where id=d.id;
  elsif p_cmd='delete' then delete from devices where id=d.id;
  else raise exception 'bad command'; end if;
end $$;

create or replace function public.nada_dev_update(p_token uuid, p_id uuid, p_cfg jsonb)
returns void language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token);
begin
  update devices set
    name=coalesce(left(p_cfg->>'name',40),name), crop=coalesce(p_cfg->>'crop',crop), qty=coalesce((p_cfg->>'qty')::numeric,qty),
    method=coalesce(p_cfg->>'method',method), flow_lpm=coalesce((p_cfg->>'flow_lpm')::numeric,flow_lpm),
    usual_min=case when p_cfg ? 'usual_min' then nullif(p_cfg->>'usual_min','')::numeric else usual_min end,
    start_hour=coalesce((p_cfg->>'start_hour')::int,start_hour),
    ec=case when p_cfg ? 'ec' then nullif(p_cfg->>'ec','')::numeric else ec end,
    plan_day=null  -- settings changed: Nada recalculates today's plan within 5 minutes
  where id=p_id and owner=pid;
end $$;

-- queues today's automatic watering for every valve whose start hour has come (service role only)
create or replace function public.nada_valves_dispatch()
returns json language plpgsql security definer set search_path=public as $$
declare today date := (now() at time zone 'Asia/Dubai')::date; hr int := extract(hour from now() at time zone 'Asia/Dubai')::int; n int := 0; z int := 0;
begin
  update devices set auto_day=today, auto_note='No watering needed today'
   where mode='auto' and last_seen is not null and plan_day=today and coalesce(plan_min,0)<=0
     and auto_day is distinct from today and skip_date is distinct from today
     and hr>=start_hour and hr<start_hour+3;
  get diagnostics z = row_count;
  update devices set cmd='open', cmd_min=least(180,greatest(1,ceil(plan_min)))::int, cmd_litres=plan_l, cmd_src='auto', cmd_at=now(),
         auto_day=today, auto_note='Automatic watering sent'
   where mode='auto' and last_seen is not null and plan_day=today and plan_min>0
     and auto_day is distinct from today and skip_date is distinct from today
     and hr>=start_hour and hr<start_hour+3 and state<>'open';
  get diagnostics n = row_count;
  return json_build_object('sent',n,'no_need',z,'hour',hr);
end $$;
revoke all on function public.nada_valves_dispatch() from public, anon, authenticated;
grant execute on function public.nada_valves_dispatch() to service_role;

create or replace function public.nada_dev_list(p_token uuid)
returns json language sql security definer set search_path=public stable as $$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.usual_min,d.start_hour,d.ec,d.mode,
      coalesce(d.skip_date=(now() at time zone 'Asia/Dubai')::date,false) as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_et0 end plan_et0,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_rain end plan_rain,
      coalesce(d.auto_day=(now() at time zone 'Asia/Dubai')::date,false) as auto_done, d.auto_note,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs
    from devices d where d.owner=nada_pid(p_token)) x $$;

-- every 5 minutes (replace <PROJECT_REF> and <ANON_KEY>):
-- select cron.schedule('nada-valves-5min', '*/5 * * * *', $$
--   select net.http_post(url := 'https://<PROJECT_REF>.supabase.co/functions/v1/nada-valves',
--     headers := jsonb_build_object('Content-Type','application/json','Authorization','Bearer <ANON_KEY>'),
--     body := '{}'::jsonb, timeout_milliseconds := 30000);
-- $$);

-------------------------------------------------------------------------------
-- 7. Valve alerts from the flow meter (burst, blockage, no water, leak while closed)
-------------------------------------------------------------------------------
create table public.device_alerts(
  id bigserial primary key,
  device uuid not null references public.devices(id) on delete cascade,
  created_at timestamptz not null default now(),
  kind text not null check (kind in ('leak','burst','blockage','nowater')),
  value numeric,
  seen boolean not null default false);
alter table public.device_alerts enable row level security;
create index device_alerts_dev on public.device_alerts(device, created_at desc);

create or replace function public.nada_dev_alert(p_key uuid, p_kind text, p_value numeric)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; recent int;
begin
  select * into d from devices where key=p_key;
  if d.id is null then raise exception 'unknown device'; end if;
  select count(*) into recent from device_alerts where device=d.id and kind=p_kind and created_at>now()-interval '30 minutes';
  if recent=0 then insert into device_alerts(device,kind,value) values(d.id,p_kind,p_value); end if;
  return json_build_object('ok',true);
end $$;

create or replace function public.nada_dev_list(p_token uuid)
returns json language sql security definer set search_path=public stable as $$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.usual_min,d.start_hour,d.ec,d.mode,
      coalesce(d.skip_date=(now() at time zone 'Asia/Dubai')::date,false) as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_et0 end plan_et0,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_rain end plan_rain,
      coalesce(d.auto_day=(now() at time zone 'Asia/Dubai')::date,false) as auto_done, d.auto_note,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs,
      (select json_agg(json_build_object('id',a.id,'at',a.created_at,'kind',a.kind,'value',a.value) order by a.created_at desc)
         from device_alerts a where a.device=d.id and not a.seen and a.created_at>now()-interval '2 days') alerts
    from devices d where d.owner=nada_pid(p_token)) x $$;

create or replace function public.nada_dev_ack(p_token uuid, p_id uuid)
returns void language sql security definer set search_path=public as $$
  update device_alerts set seen=true where device in (select id from devices where id=p_id and owner=nada_pid(p_token)) $$;

grant execute on function public.nada_dev_alert(uuid,text,numeric), public.nada_dev_ack(uuid,uuid) to anon, authenticated;

-------------------------------------------------------------------------------
-- 8. Valve learns its own flow, Automatic/Manual, line-leak and phone notifications
-------------------------------------------------------------------------------
alter table public.devices add column if not exists flow_measured boolean not null default false;
alter table public.device_alerts drop constraint if exists device_alerts_kind_check;
alter table public.device_alerts add constraint device_alerts_kind_check check (kind in ('leak','lineleak','burst','blockage','nowater','offline'));
alter table public.device_alerts add column if not exists notified_at timestamptz;

-- phone notification subscriptions (Web Push)
create table if not exists public.push_subs(
  id bigserial primary key,
  created_at timestamptz not null default now(),
  player uuid not null references public.players(id) on delete cascade,
  endpoint text unique not null check (char_length(endpoint)<=1000 and endpoint like 'https://%'),
  p256dh text not null check (char_length(p256dh)<=200),
  auth text not null check (char_length(auth)<=100),
  lang text not null default 'ar' check (lang in ('ar','en')));
alter table public.push_subs enable row level security;

-- server-only settings (the Web Push private key). No policies and no grants: only the service role reads it.
create table if not exists public.app_secrets(name text primary key, value text not null);
alter table public.app_secrets enable row level security;
revoke all on public.app_secrets from anon, authenticated;

create or replace function public.nada_push_sub(p_token uuid, p_sub jsonb, p_lang text)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token);
begin
  if (select count(*) from push_subs where player=pid)>=5 then
    delete from push_subs where id=(select id from push_subs where player=pid order by created_at limit 1);
  end if;
  insert into push_subs(player,endpoint,p256dh,auth,lang)
  values(pid,p_sub->>'endpoint',p_sub->'keys'->>'p256dh',p_sub->'keys'->>'auth',case when p_lang='en' then 'en' else 'ar' end)
  on conflict(endpoint) do update set player=excluded.player,p256dh=excluded.p256dh,auth=excluded.auth,lang=excluded.lang;
  return json_build_object('ok',true);
end $$;
grant execute on function public.nada_push_sub(uuid,jsonb,text) to anon, authenticated;

-- each run report teaches Nada the line's real flow (litres counted by the flow meter / minutes)
create or replace function public.nada_dev_run(p_key uuid, p_minutes numeric, p_litres numeric, p_planned_l numeric, p_source text)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; n int; base numeric; used numeric; saved numeric := 0; pts int := 0; f numeric;
begin
  select * into d from devices where key=p_key for update;
  if d.id is null then raise exception 'unknown device'; end if;
  select count(*) into n from device_runs where device=d.id and created_at>now()-interval '1 day';
  if n>=12 then raise exception 'Too many runs today'; end if;
  -- learn the flow from runs of 3 minutes or more
  if p_litres>0 and p_minutes>=3 then
    f := p_litres/p_minutes;
    if not d.flow_measured then
      update devices set flow_lpm=round(least(9999,f),2), flow_measured=true where id=d.id; d.flow_lpm := round(least(9999,f),2);
    elsif f between d.flow_lpm*0.5 and d.flow_lpm*1.5 then
      update devices set flow_lpm=round(0.7*d.flow_lpm+0.3*f,2) where id=d.id;
    end if;
  end if;
  used := coalesce(p_litres, least(p_minutes,180)*d.flow_lpm);
  if p_source='auto' and d.usual_min is not null then
    base := d.usual_min*d.flow_lpm;
    saved := greatest(0, base-used);
  end if;
  insert into device_runs(device,minutes,litres,planned_l,baseline_l,saved_l,source)
  values(d.id,least(greatest(p_minutes,0),180),used,p_planned_l,base,saved,p_source);
  if saved>0 then
    insert into points_log(player,kind,pts,qty) values(d.owner,'saved_litres',0,saved);
    pts := nada_award(d.owner,'water_saved',least(30,floor(saved/10))::int,null);
  end if;
  return json_build_object('saved_l',saved,'pts',pts,'flow_lpm',d.flow_lpm);
end $$;

create or replace function public.nada_dev_sync(p_key uuid, p_state text, p_fw text, p_plan_min numeric, p_plan_l numeric)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; today date := (now() at time zone 'Asia/Dubai')::date; c text; cm int; cl numeric; cs text; ttl interval;
begin
  select * into d from devices where key=p_key for update;
  if d.id is null then raise exception 'unknown device'; end if;
  ttl := case when d.cmd_src='auto' then interval '3 hours' else interval '10 minutes' end;
  if d.cmd is not null and d.cmd_at > now() - ttl then
    c := d.cmd; cm := d.cmd_min; cl := d.cmd_litres; cs := coalesce(d.cmd_src,'manual');
  end if;
  update devices set last_seen=now(), state=coalesce(nullif(p_state,''),state), fw=left(coalesce(p_fw,fw),20),
    cmd=null, cmd_min=null, cmd_at=null, cmd_litres=null, cmd_src=null where id=d.id;
  return json_build_object('name',d.name,'lat',d.lat,'lon',d.lon,'crop',d.crop,'qty',d.qty,'method',d.method,
    'flow_lpm',d.flow_lpm,'flow_measured',d.flow_measured,'usual_min',d.usual_min,'start_hour',d.start_hour,'ec',d.ec,'mode',d.mode,
    'skip_today',coalesce(d.skip_date=today,false),
    'plan_day',d.plan_day,'plan_min',d.plan_min,'plan_l',d.plan_l,'auto_done',coalesce(d.auto_day=today,false),
    'cmd',c,'cmd_min',cm,'cmd_litres',cl,'cmd_src',cs,'server_time',now());
end $$;

-- 'on' = manual on until 'close' (the box closes itself after 3 hours for safety)
create or replace function public.nada_dev_cmd(p_token uuid, p_id uuid, p_cmd text, p_min int)
returns void language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); d devices; today date := (now() at time zone 'Asia/Dubai')::date;
begin
  select * into d from devices where id=p_id and owner=pid for update;
  if d.id is null then raise exception 'unknown valve'; end if;
  if p_cmd='open' then update devices set cmd='open',cmd_min=least(180,greatest(1,coalesce(p_min,10))),cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='on' then update devices set cmd='open',cmd_min=180,cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='water' then
    if d.plan_day is distinct from today or d.plan_min is null then raise exception 'No plan for today yet'; end if;
    if d.auto_day=today then raise exception 'Already watered today'; end if;
    update devices set cmd='open',cmd_min=case when d.flow_measured then least(180,greatest(1,ceil(d.plan_min)))::int else 180 end,cmd_litres=d.plan_l,cmd_src='auto',cmd_at=now(),
      auto_day=today,auto_note='Watered on request' where id=d.id;
  elsif p_cmd='close' then update devices set cmd='close',cmd_min=null,cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='skip' then update devices set skip_date=today where id=d.id;
  elsif p_cmd='unskip' then update devices set skip_date=null where id=d.id;
  elsif p_cmd in ('auto','off') then update devices set mode=p_cmd where id=d.id;
  elsif p_cmd='newcode' then update devices set pair_code=nada_code(),pair_until=now()+interval '24 hours',key=gen_random_uuid(),last_seen=null where id=d.id;
  elsif p_cmd='delete' then delete from devices where id=d.id;
  else raise exception 'bad command'; end if;
end $$;

create or replace function public.nada_valves_dispatch()
returns json language plpgsql security definer set search_path=public as $$
declare today date := (now() at time zone 'Asia/Dubai')::date; hr int := extract(hour from now() at time zone 'Asia/Dubai')::int; n int := 0; z int := 0; o int := 0;
begin
  update devices set auto_day=today, auto_note='No watering needed today'
   where mode='auto' and last_seen is not null and plan_day=today and coalesce(plan_min,0)<=0
     and auto_day is distinct from today and skip_date is distinct from today
     and hr>=start_hour and hr<start_hour+3;
  get diagnostics z = row_count;
  -- until the valve has measured the line's flow it stops on litres only (3-hour safety limit)
  update devices set cmd='open', cmd_min=case when flow_measured then least(180,greatest(1,ceil(plan_min)))::int else 180 end,
         cmd_litres=plan_l, cmd_src='auto', cmd_at=now(), auto_day=today, auto_note='Automatic watering sent'
   where mode='auto' and last_seen is not null and plan_day=today and plan_min>0
     and auto_day is distinct from today and skip_date is distinct from today
     and hr>=start_hour and hr<start_hour+3 and state<>'open';
  get diagnostics n = row_count;
  -- a valve silent for 30 minutes: one "offline" alert per 12 hours
  insert into device_alerts(device,kind,value)
  select d.id,'offline',round(extract(epoch from now()-d.last_seen)/60)
    from devices d where d.last_seen < now()-interval '30 minutes' and d.last_seen > now()-interval '3 days'
     and not exists(select 1 from device_alerts a where a.device=d.id and a.kind='offline' and a.created_at>now()-interval '12 hours');
  get diagnostics o = row_count;
  return json_build_object('sent',n,'no_need',z,'offline',o,'hour',hr);
end $$;
revoke all on function public.nada_valves_dispatch() from public, anon, authenticated;
grant execute on function public.nada_valves_dispatch() to service_role;

create or replace function public.nada_dev_list(p_token uuid)
returns json language sql security definer set search_path=public stable as $$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.flow_measured,d.usual_min,d.start_hour,d.ec,d.mode,
      coalesce(d.skip_date=(now() at time zone 'Asia/Dubai')::date,false) as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_et0 end plan_et0,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_rain end plan_rain,
      coalesce(d.auto_day=(now() at time zone 'Asia/Dubai')::date,false) as auto_done, d.auto_note,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs,
      (select json_agg(json_build_object('id',a.id,'at',a.created_at,'kind',a.kind,'value',a.value) order by a.created_at desc)
         from device_alerts a where a.device=d.id and not a.seen and a.created_at>now()-interval '2 days') alerts
    from devices d where d.owner=nada_pid(p_token)) x $$;

-- every new alert is sent to the owner's phones at once by the nada-push function
create or replace function public.nada_alert_push() returns trigger language plpgsql security definer set search_path=public as $$
begin
  perform net.http_post(url := 'https://<PROJECT_REF>.supabase.co/functions/v1/nada-push',
    headers := jsonb_build_object('Content-Type','application/json','Authorization','Bearer <ANON_KEY>'),
    body := jsonb_build_object('alert',new.id), timeout_milliseconds := 20000);
  return new;
end $$;
drop trigger if exists device_alerts_push on public.device_alerts;
create trigger device_alerts_push after insert on public.device_alerts for each row execute function public.nada_alert_push();

-- then, once: insert into public.app_secrets(name,value) values('vapid_public','<VAPID public key>'),('vapid_private','<VAPID private key>');
-- (make a key pair with: npx web-push generate-vapid-keys)

-- ===================== 9. Demo mode (shorter alert times for showing leaks live) =====================
alter table devices add column if not exists demo boolean not null default false;

create or replace function public.nada_dev_sync(p_key uuid, p_state text, p_fw text, p_plan_min numeric, p_plan_l numeric)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; today date := (now() at time zone 'Asia/Dubai')::date; c text; cm int; cl numeric; cs text; ttl interval;
begin
  select * into d from devices where key=p_key for update;
  if d.id is null then raise exception 'unknown device'; end if;
  ttl := case when d.cmd_src='auto' then interval '3 hours' else interval '10 minutes' end;
  if d.cmd is not null and d.cmd_at > now() - ttl then
    c := d.cmd; cm := d.cmd_min; cl := d.cmd_litres; cs := coalesce(d.cmd_src,'manual');
  end if;
  update devices set last_seen=now(), state=coalesce(nullif(p_state,''),state), fw=left(coalesce(p_fw,fw),20),
    cmd=null, cmd_min=null, cmd_at=null, cmd_litres=null, cmd_src=null where id=d.id;
  return json_build_object('name',d.name,'lat',d.lat,'lon',d.lon,'crop',d.crop,'qty',d.qty,'method',d.method,
    'flow_lpm',d.flow_lpm,'flow_measured',d.flow_measured,'usual_min',d.usual_min,'start_hour',d.start_hour,'ec',d.ec,'mode',d.mode,
    'skip_today',coalesce(d.skip_date=today,false),
    'plan_day',d.plan_day,'plan_min',d.plan_min,'plan_l',d.plan_l,'auto_done',coalesce(d.auto_day=today,false),
    'demo',d.demo,'cmd',c,'cmd_min',cm,'cmd_litres',cl,'cmd_src',cs,'server_time',now());
end $$;

create or replace function public.nada_dev_cmd(p_token uuid, p_id uuid, p_cmd text, p_min int)
returns void language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); d devices; today date := (now() at time zone 'Asia/Dubai')::date;
begin
  select * into d from devices where id=p_id and owner=pid for update;
  if d.id is null then raise exception 'unknown valve'; end if;
  if p_cmd='open' then update devices set cmd='open',cmd_min=least(180,greatest(1,coalesce(p_min,10))),cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='on' then update devices set cmd='open',cmd_min=180,cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='water' then
    if d.plan_day is distinct from today or d.plan_min is null then raise exception 'No plan for today yet'; end if;
    if d.auto_day=today then raise exception 'Already watered today'; end if;
    update devices set cmd='open',cmd_min=case when d.flow_measured then least(180,greatest(1,ceil(d.plan_min)))::int else 180 end,cmd_litres=d.plan_l,cmd_src='auto',cmd_at=now(),
      auto_day=today,auto_note='Watered on request' where id=d.id;
  elsif p_cmd='close' then update devices set cmd='close',cmd_min=null,cmd_litres=null,cmd_src='manual',cmd_at=now() where id=d.id;
  elsif p_cmd='skip' then update devices set skip_date=today where id=d.id;
  elsif p_cmd='unskip' then update devices set skip_date=null where id=d.id;
  elsif p_cmd in ('demo_on','demo_off') then update devices set demo=(p_cmd='demo_on') where id=d.id;
  elsif p_cmd in ('auto','off') then update devices set mode=p_cmd where id=d.id;
  elsif p_cmd='newcode' then update devices set pair_code=nada_code(),pair_until=now()+interval '24 hours',key=gen_random_uuid(),last_seen=null where id=d.id;
  elsif p_cmd='delete' then delete from devices where id=d.id;
  else raise exception 'bad command'; end if;
end $$;

create or replace function public.nada_dev_list(p_token uuid)
returns json language sql security definer set search_path=public stable as $$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.flow_measured,d.usual_min,d.start_hour,d.ec,d.mode,
      coalesce(d.skip_date=(now() at time zone 'Asia/Dubai')::date,false) as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,d.demo,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_et0 end plan_et0,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_rain end plan_rain,
      coalesce(d.auto_day=(now() at time zone 'Asia/Dubai')::date,false) as auto_done, d.auto_note,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs,
      (select json_agg(json_build_object('id',a.id,'at',a.created_at,'kind',a.kind,'value',a.value) order by a.created_at desc)
         from device_alerts a where a.device=d.id and not a.seen and a.created_at>now()-interval '2 days') alerts
    from devices d where d.owner=nada_pid(p_token)) x $$;
-- ===================== 10. Waste pickup requests (photo + location, ready to send to Tadweer) =====================
create table if not exists public.waste_pickups(
  id uuid primary key default gen_random_uuid(),
  ref text unique not null,
  created_at timestamptz not null default now(),
  player uuid not null,
  kind text not null check (length(kind) <= 40),
  loads int not null check (loads between 1 and 50),
  lat float8, lon float8,
  photo text not null check (length(photo) <= 400000),
  note text check (length(note) <= 300),
  status text not null default 'new' check (status in ('new','sent','collected'))
);
alter table public.waste_pickups enable row level security;
revoke all on public.waste_pickups from anon, authenticated;

create or replace function public.nada_pickup(p_token uuid, p_kind text, p_loads int, p_lat float8, p_lon float8, p_photo text, p_note text)
returns json language plpgsql security definer set search_path=public as $$
declare pid uuid := nada_pid(p_token); r text; recent int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  if p_photo is null or length(p_photo) < 100 then raise exception 'photo required'; end if;
  select count(*) into recent from waste_pickups where player=pid and created_at > now()-interval '1 day';
  if recent >= 5 then raise exception 'too many requests today'; end if;
  r := 'NADA-' || upper(substr(md5(gen_random_uuid()::text),1,6));
  insert into waste_pickups(ref,player,kind,loads,lat,lon,photo,note)
    values(r,pid,left(p_kind,40),greatest(1,least(50,coalesce(p_loads,1))),p_lat,p_lon,p_photo,left(nullif(p_note,''),300));
  return json_build_object('ref',r);
end $$;
revoke all on function public.nada_pickup(uuid,text,int,float8,float8,text,text) from public;
grant execute on function public.nada_pickup(uuid,text,int,float8,float8,text,text) to anon, authenticated;
-- ===================== 11. Plant age and water salinity in every plan =====================
alter table public.devices add column if not exists age_f numeric not null default 1 check (age_f > 0 and age_f <= 1);
alter table public.plots add column if not exists age_f numeric not null default 1 check (age_f > 0 and age_f <= 1);
alter table public.plots add column if not exists ec numeric check (ec >= 0 and ec <= 60);

CREATE OR REPLACE FUNCTION public.nada_dev_add(p_token uuid, p_cfg jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare pid uuid := nada_pid(p_token); d devices; code text; n int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  select count(*) into n from devices where owner=pid; if n>=10 then raise exception 'Up to 10 valves'; end if;
  loop code := nada_code(); exit when not exists(select 1 from devices where pair_code=code); end loop;
  insert into devices(owner,pair_code,pair_until,name,lat,lon,crop,qty,method,flow_lpm,usual_min,start_hour,ec,age_f)
  values(pid,code,now()+interval '24 hours',left(coalesce(p_cfg->>'name',''),40),(p_cfg->>'lat')::float8,(p_cfg->>'lon')::float8,
    p_cfg->>'crop',(p_cfg->>'qty')::numeric,coalesce(p_cfg->>'method','drip'),(p_cfg->>'flow_lpm')::numeric,
    nullif(p_cfg->>'usual_min','')::numeric,coalesce((p_cfg->>'start_hour')::int,5),nullif(p_cfg->>'ec','')::numeric,
    least(1,greatest(0.1,coalesce(nullif(p_cfg->>'age_f','')::numeric,1))))
  returning * into d;
  return json_build_object('id',d.id,'pair_code',d.pair_code);
end $function$;

CREATE OR REPLACE FUNCTION public.nada_dev_update(p_token uuid, p_id uuid, p_cfg jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare pid uuid := nada_pid(p_token);
begin
  update devices set
    name=coalesce(left(p_cfg->>'name',40),name), crop=coalesce(p_cfg->>'crop',crop), qty=coalesce((p_cfg->>'qty')::numeric,qty),
    method=coalesce(p_cfg->>'method',method),
    flow_lpm=case when flow_measured then flow_lpm else coalesce((p_cfg->>'flow_lpm')::numeric,flow_lpm) end,
    usual_min=case when p_cfg ? 'usual_min' then nullif(p_cfg->>'usual_min','')::numeric else usual_min end,
    start_hour=coalesce((p_cfg->>'start_hour')::int,start_hour),
    ec=case when p_cfg ? 'ec' then nullif(p_cfg->>'ec','')::numeric else ec end,
    age_f=case when p_cfg ? 'age_f' then least(1,greatest(0.1,coalesce(nullif(p_cfg->>'age_f','')::numeric,1))) else age_f end,
    plan_day=null  -- settings changed: Nada recalculates today's plan within 5 minutes
  where id=p_id and owner=pid;
end $function$;

CREATE OR REPLACE FUNCTION public.nada_save(p_token uuid, p_name text, p_lang text, p_hour integer, p_active boolean, p_plots jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare fid uuid; p jsonb; i int := 0;
begin
  select id into fid from farmers where token = p_token;
  if fid is null then raise exception 'Unknown registration'; end if;
  if jsonb_array_length(coalesce(p_plots,'[]'::jsonb)) > 50 then raise exception 'Too many plots'; end if;
  update farmers set name = coalesce(p_name, name), lang = coalesce(p_lang, lang), send_hour = coalesce(p_hour, send_hour), active = coalesce(p_active, active) where id = fid;
  delete from plots where farmer_id = fid;
  for p in select * from jsonb_array_elements(coalesce(p_plots,'[]'::jsonb)) loop
    insert into plots(farmer_id, farm_name, plot_name, lat, lon, crop, qty, method, mode, flow, summer_min, save_p, sort, age_f, ec)
    values (fid, left(coalesce(p->>'farm',''),60), left(coalesce(p->>'plot',''),60), (p->>'lat')::float8, (p->>'lon')::float8,
            p->>'crop', (p->>'qty')::numeric, p->>'method', coalesce(p->>'mode','flow'), nullif(p->>'flow','')::numeric,
            nullif(p->>'summer_min','')::numeric, coalesce((p->>'save_p')::int,0), i,
            least(1,greatest(0.1,coalesce(nullif(p->>'age_f','')::numeric,1))), least(60,greatest(0,nullif(p->>'ec','')::numeric)));
    i := i + 1;
  end loop;
end $function$;
-- 13. Manual on stops at today's planned litres; safety time = 1.5 x plan time (5 min to 3 h), 60 min with no plan (applied live)
-- 12. Live flow while the valve is open
alter table devices add column if not exists live_l numeric, add column if not exists live_lpm numeric, add column if not exists live_at timestamptz;
drop function if exists nada_dev_sync(uuid,text,text,numeric,numeric);
create or replace function nada_dev_sync(p_key uuid, p_state text, p_fw text, p_plan_min numeric, p_plan_l numeric, p_live_l numeric default null, p_live_lpm numeric default null)
returns json language plpgsql security definer set search_path=public as $$
declare d devices; today date := (now() at time zone 'Asia/Dubai')::date; c text; cm int; cl numeric; cs text; ttl interval;
begin
  select * into d from devices where key=p_key for update;
  if d.id is null then raise exception 'unknown device'; end if;
  ttl := case when d.cmd_src='auto' then interval '3 hours' else interval '10 minutes' end;
  if d.cmd is not null and d.cmd_at > now() - ttl then
    c := d.cmd; cm := d.cmd_min; cl := d.cmd_litres; cs := coalesce(d.cmd_src,'manual');
  end if;
  update devices set last_seen=now(), state=coalesce(nullif(p_state,''),state), fw=left(coalesce(p_fw,fw),20),
    live_l=case when p_state='open' then p_live_l end, live_lpm=case when p_state='open' then p_live_lpm end,
    live_at=case when p_state='open' then now() end,
    cmd=null, cmd_min=null, cmd_at=null, cmd_litres=null, cmd_src=null where id=d.id;
  return json_build_object('name',d.name,'lat',d.lat,'lon',d.lon,'crop',d.crop,'qty',d.qty,'method',d.method,
    'flow_lpm',d.flow_lpm,'flow_measured',d.flow_measured,'usual_min',d.usual_min,'start_hour',d.start_hour,'ec',d.ec,'mode',d.mode,
    'skip_today',coalesce(d.skip_date=today,false),
    'plan_day',d.plan_day,'plan_min',d.plan_min,'plan_l',d.plan_l,'auto_done',coalesce(d.auto_day=today,false),
    'demo',d.demo,'cmd',c,'cmd_min',cm,'cmd_litres',cl,'cmd_src',cs,'server_time',now());
end $$;
grant execute on function nada_dev_sync(uuid,text,text,numeric,numeric,numeric,numeric) to anon, authenticated;
create or replace function nada_dev_list(p_token uuid) returns json language sql stable security definer set search_path to 'public' as $function$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.flow_measured,d.usual_min,d.start_hour,d.ec,d.mode,
      coalesce(d.skip_date=(now() at time zone 'Asia/Dubai')::date,false) as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,d.demo,
      case when d.state='open' and d.live_at>now()-interval '30 seconds' then d.live_l end live_l,
      case when d.state='open' and d.live_at>now()-interval '30 seconds' then d.live_lpm end live_lpm,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_et0 end plan_et0,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_rain end plan_rain,
      coalesce(d.auto_day=(now() at time zone 'Asia/Dubai')::date,false) as auto_done, d.auto_note,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs,
      (select json_agg(json_build_object('id',a.id,'at',a.created_at,'kind',a.kind,'value',a.value) order by a.created_at desc)
         from device_alerts a where a.device=d.id and not a.seen and a.created_at>now()-interval '2 days') alerts
    from devices d where d.owner=nada_pid(p_token)) x $function$;
-- 14. Exact start times: devices.start_min (0-59); nada_valves_dispatch compares minutes; nada-valves cron runs every minute;
--     nada_dev_update takes start_min and re-arms today if the new time is still ahead; nada_dev_run allows 100 runs/day (applied live)
-- 15. nada_dev_alert repeats the same alert after 3 min (20 s in demo mode) instead of 30 min (applied live)
-- 16. Farmer's "+10% more water": extra share added on top of Nada's calculated amount (0-30%)
alter table public.devices add column if not exists extra_p int not null default 0 check (extra_p between 0 and 30);
alter table public.plots add column if not exists extra_p int not null default 0 check (extra_p between 0 and 30);

CREATE OR REPLACE FUNCTION public.nada_dev_add(p_token uuid, p_cfg jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare pid uuid := nada_pid(p_token); d devices; code text; n int;
begin
  if pid is null then raise exception 'unknown player'; end if;
  select count(*) into n from devices where owner=pid; if n>=10 then raise exception 'Up to 10 valves'; end if;
  loop code := nada_code(); exit when not exists(select 1 from devices where pair_code=code); end loop;
  insert into devices(owner,pair_code,pair_until,name,lat,lon,crop,qty,method,flow_lpm,usual_min,start_hour,ec,age_f,extra_p)
  values(pid,code,now()+interval '24 hours',left(coalesce(p_cfg->>'name',''),40),(p_cfg->>'lat')::float8,(p_cfg->>'lon')::float8,
    p_cfg->>'crop',(p_cfg->>'qty')::numeric,coalesce(p_cfg->>'method','drip'),(p_cfg->>'flow_lpm')::numeric,
    nullif(p_cfg->>'usual_min','')::numeric,coalesce((p_cfg->>'start_hour')::int,5),nullif(p_cfg->>'ec','')::numeric,
    least(1,greatest(0.1,coalesce(nullif(p_cfg->>'age_f','')::numeric,1))),
    least(30,greatest(0,coalesce(nullif(p_cfg->>'extra_p','')::int,0))))
  returning * into d;
  return json_build_object('id',d.id,'pair_code',d.pair_code);
end $function$;

CREATE OR REPLACE FUNCTION public.nada_dev_update(p_token uuid, p_id uuid, p_cfg jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare pid uuid := nada_pid(p_token);
begin
  update devices set
    name=coalesce(left(p_cfg->>'name',40),name), crop=coalesce(p_cfg->>'crop',crop), qty=coalesce((p_cfg->>'qty')::numeric,qty),
    method=coalesce(p_cfg->>'method',method),
    flow_lpm=case when flow_measured then flow_lpm else coalesce((p_cfg->>'flow_lpm')::numeric,flow_lpm) end,
    usual_min=case when p_cfg ? 'usual_min' then nullif(p_cfg->>'usual_min','')::numeric else usual_min end,
    start_hour=coalesce((p_cfg->>'start_hour')::int,start_hour),
    start_min=case when p_cfg ? 'start_hour' then least(59,greatest(0,coalesce(nullif(p_cfg->>'start_min','')::int,0))) else start_min end,
    auto_day=case when p_cfg ? 'start_hour' and (now() at time zone 'Asia/Dubai')::time < make_time((p_cfg->>'start_hour')::int, least(59,greatest(0,coalesce(nullif(p_cfg->>'start_min','')::int,0))),0) then null else auto_day end,
    ec=case when p_cfg ? 'ec' then nullif(p_cfg->>'ec','')::numeric else ec end,
    age_f=case when p_cfg ? 'age_f' then least(1,greatest(0.1,coalesce(nullif(p_cfg->>'age_f','')::numeric,1))) else age_f end,
    extra_p=case when p_cfg ? 'extra_p' then least(30,greatest(0,coalesce(nullif(p_cfg->>'extra_p','')::int,0))) else extra_p end,
    plan_day=null
  where id=p_id and owner=pid;
end $function$;

CREATE OR REPLACE FUNCTION public.nada_save(p_token uuid, p_name text, p_lang text, p_hour integer, p_active boolean, p_plots jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare fid uuid; p jsonb; i int := 0;
begin
  select id into fid from farmers where token = p_token;
  if fid is null then raise exception 'Unknown registration'; end if;
  if jsonb_array_length(coalesce(p_plots,'[]'::jsonb)) > 50 then raise exception 'Too many plots'; end if;
  update farmers set name = coalesce(p_name, name), lang = coalesce(p_lang, lang), send_hour = coalesce(p_hour, send_hour), active = coalesce(p_active, active) where id = fid;
  delete from plots where farmer_id = fid;
  for p in select * from jsonb_array_elements(coalesce(p_plots,'[]'::jsonb)) loop
    insert into plots(farmer_id, farm_name, plot_name, lat, lon, crop, qty, method, mode, flow, summer_min, save_p, sort, age_f, ec, extra_p)
    values (fid, left(coalesce(p->>'farm',''),60), left(coalesce(p->>'plot',''),60), (p->>'lat')::float8, (p->>'lon')::float8,
            p->>'crop', (p->>'qty')::numeric, p->>'method', coalesce(p->>'mode','flow'), nullif(p->>'flow','')::numeric,
            nullif(p->>'summer_min','')::numeric, coalesce((p->>'save_p')::int,0), i,
            least(1,greatest(0.1,coalesce(nullif(p->>'age_f','')::numeric,1))), least(60,greatest(0,nullif(p->>'ec','')::numeric)),
            least(30,greatest(0,coalesce(nullif(p->>'extra_p','')::int,0))));
    i := i + 1;
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION public.nada_dev_list(p_token uuid)
 RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  select coalesce(json_agg(x order by x.created_at),'[]'::json) from (
    select d.id,d.created_at,d.name,d.crop,d.qty,d.method,d.flow_lpm,d.flow_measured,d.usual_min,d.start_hour,d.start_min,d.ec,d.mode,d.extra_p,
      coalesce(d.skip_date=(now() at time zone 'Asia/Dubai')::date,false) as skip_today, d.cmd,d.cmd_min,d.state,d.last_seen,d.fw,d.demo,
      case when d.state='open' and d.live_at>now()-interval '30 seconds' then d.live_l end live_l,
      case when d.state='open' and d.live_at>now()-interval '30 seconds' then d.live_lpm end live_lpm,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_min end plan_min,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_l end plan_l,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_et0 end plan_et0,
      case when d.plan_day=(now() at time zone 'Asia/Dubai')::date then d.plan_rain end plan_rain,
      coalesce(d.auto_day=(now() at time zone 'Asia/Dubai')::date,false) as auto_done, d.auto_note,
      case when d.last_seen is null then d.pair_code end pair_code,
      (select coalesce(sum(saved_l),0) from device_runs r where r.device=d.id) saved_total,
      (select coalesce(sum(litres),0) from device_runs r where r.device=d.id) used_total,
      (select json_agg(json_build_object('at',r.created_at,'min',r.minutes,'l',r.litres,'saved',r.saved_l,'src',r.source) order by r.created_at desc)
         from (select * from device_runs r2 where r2.device=d.id order by created_at desc limit 5) r) runs,
      (select json_agg(json_build_object('id',a.id,'at',a.created_at,'kind',a.kind,'value',a.value) order by a.created_at desc)
         from device_alerts a where a.device=d.id and not a.seen and a.created_at>now()-interval '2 days') alerts
    from devices d where d.owner=nada_pid(p_token)) x $function$;
