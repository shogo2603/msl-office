-- =====================================================================
-- MSL Office Attendance — Supabase setup
-- Paste all of this into Supabase "SQL Editor" and press Run. Safe to run again.
-- ★ Change 'owner@example.com' below to the owner's email (the owner becomes admin).
-- =====================================================================

create or replace function public.gl_owner_email() returns text
language sql immutable as $$ select lower('owner@example.com') $$;

create table if not exists public.docs (
  path       text primary key,
  col        text not null default '',
  uid        text,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create index if not exists docs_col_idx on public.docs (col);
create index if not exists docs_uid_idx on public.docs (uid);
alter table public.docs enable row level security;

create or replace function public.gl_role() returns text
language sql stable security definer set search_path = public as $$
  select data->>'role' from public.docs where path = 'members/' || auth.uid()::text
$$;
-- "staff" here means: may see and manage everyone (admin or owner)
create or replace function public.gl_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.gl_role() in ('admin','owner'), false)
$$;
create or replace function public.gl_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.gl_role() = 'owner', false)
$$;
create or replace function public.gl_my_email() returns text
language sql stable security definer set search_path = public, auth as $$
  select lower(email) from auth.users where id = auth.uid()
$$;
create or replace function public.gl_am_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select public.gl_owner() or (
    public.gl_my_email() = public.gl_owner_email()
    and not exists (select 1 from public.docs where col = 'members' and data->>'role' = 'owner'))
$$;

create or replace function public.jsonb_deep_merge(a jsonb, b jsonb) returns jsonb
language plpgsql immutable as $$
declare k text; r jsonb;
begin
  if a is null or jsonb_typeof(a) <> 'object' or jsonb_typeof(b) <> 'object' then return b; end if;
  r := a;
  for k in select jsonb_object_keys(b) loop
    if r ? k and jsonb_typeof(r->k) = 'object' and jsonb_typeof(b->k) = 'object' then
      r := jsonb_set(r, array[k], public.jsonb_deep_merge(r->k, b->k));
    else
      r := r || jsonb_build_object(k, b->k);
    end if;
  end loop;
  return r;
end $$;

create or replace function public.jsonb_keep(n jsonb, o jsonb, keys text[]) returns jsonb
language sql immutable as $$
  select (n - keys) || coalesce((select jsonb_object_agg(k, o->k) from unnest(keys) k where o ? k), '{}'::jsonb)
$$;

create or replace function public.gl_dist(lat1 float8, lng1 float8, lat2 float8, lng2 float8) returns float8
language sql immutable as $$
  select 2 * 6371000 * asin(sqrt(power(sin(radians(lat2 - lat1) / 2), 2)
    + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)))
$$;

-- distance from the office (default: The Orient Square, 300 m; GPS error allowance up to 100 m)
create or replace function public.gl_near(part jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s jsonb; d float8; la float8; ln float8; r float8;
begin
  if part is null or part->>'lat' is null then return part - 'dist' || jsonb_build_object('near', null); end if;
  select data into s from public.docs where path = 'office/settings';
  la := coalesce((s->>'lat')::float8, 14.5853); ln := coalesce((s->>'lng')::float8, 121.0613);
  r := coalesce((s->>'radius')::float8, 300);
  d := public.gl_dist((part->>'lat')::float8, (part->>'lng')::float8, la, ln);
  return part || jsonb_build_object('dist', round(d), 'near', d <= r + least(coalesce((part->>'acc')::float8, 0), 100));
end $$;

-- ---------- the guard ----------
create or replace function public.gl_guard() returns trigger
language plpgsql security invoker set search_path = public as $$
declare me text := auth.uid()::text; staff boolean := public.gl_staff(); id text; c text;
  nowms bigint := (extract(epoch from now()) * 1000)::bigint; o jsonb;
begin
  new.col := regexp_replace(new.path, '/[^/]+$', '');
  id := regexp_replace(new.path, '^.*/', '');
  c := new.col;
  new.uid := case
    when c = 'members' then id
    when c = 'att' then split_part(id, '_', 2)
    when c in ('leave','photos') then new.data->>'uid'
    else null end;
  new.updated_at := now();
  o := case when tg_op = 'UPDATE' then old.data else '{}'::jsonb end;

  if c = 'att' then
    -- check-in / check-out time comes from the server clock, and can be set only once
    if o->'in' is null then
      if new.data->'in' is not null then new.data := jsonb_set(new.data, '{in}', public.gl_near(new.data->'in') || jsonb_build_object('at', nowms)); end if;
    else new.data := jsonb_set(new.data, '{in}', o->'in'); end if;
    if o->'out' is null then
      if new.data->'out' is not null then new.data := jsonb_set(new.data, '{out}', public.gl_near(new.data->'out') || jsonb_build_object('at', nowms)); end if;
    else new.data := jsonb_set(new.data, '{out}', o->'out'); end if;
    -- corrections: only admins, always with who/when, and every change is kept in "log"
    if current_user = 'authenticated' and not staff then
      new.data := public.jsonb_keep(new.data, o, array['fix','log']);
    elsif new.data->'fix' is distinct from o->'fix' and new.data->'fix' is not null then
      new.data := jsonb_set(new.data, '{fix}', (new.data->'fix') || jsonb_build_object('by', coalesce(me, 'sql'), 'at', nowms));
      new.data := jsonb_set(new.data, '{log}', coalesce(o->'log', '[]'::jsonb) || jsonb_build_array(new.data->'fix'));
    else
      new.data := jsonb_set(new.data, '{log}', coalesce(o->'log', '[]'::jsonb));
    end if;
  end if;

  if current_user <> 'authenticated' then return new; end if;
  if pg_column_size(new.data) > 600000 then raise exception 'too large'; end if;

  if c = 'members' then
    if pg_column_size(new.data) > 20000 then raise exception 'too large'; end if;
    if tg_op = 'INSERT' and new.uid = me and public.gl_am_owner() then
      new.data := jsonb_set(new.data, '{role}', '"owner"');
    elsif tg_op = 'INSERT' and not staff then
      new.data := jsonb_set(new.data, '{role}', '"employee"');
      new.data := jsonb_set(new.data, '{active}', 'true');
    elsif tg_op = 'UPDATE' then
      if not staff then new.data := public.jsonb_keep(new.data, o, array['role','active','start','end']);
      elsif not public.gl_owner() then new.data := public.jsonb_keep(new.data, o, array['role']);
      end if;
    end if;
  elsif c = 'att' and not staff then
    -- employees: only within the office area, and only for today (Manila time)
    if split_part(id, '_', 1) <> to_char(now() at time zone 'Asia/Manila', 'YYYY-MM-DD') then raise exception 'not today'; end if;
    if o->'in' is null and new.data->'in' is not null and coalesce((new.data->'in'->>'near')::boolean, false) = false then
      raise exception 'not at office';
    end if;
  elsif c = 'leave' and not staff then
    if tg_op = 'INSERT' then new.data := new.data || '{"status":"pending"}'::jsonb - 'by' - 'decidedAt';
    else
      if o->>'status' <> 'pending' then raise exception 'already decided'; end if;
      new.data := public.jsonb_keep(new.data, o, array['status','by','decidedAt','uid']);
    end if;
  end if;
  if c = 'leave' and staff and new.data->>'status' is distinct from o->>'status' then
    new.data := new.data || jsonb_build_object('by', me, 'decidedAt', nowms);
  end if;
  return new;
end $$;

drop trigger if exists gl_guard on public.docs;
create trigger gl_guard before insert or update on public.docs for each row execute function public.gl_guard();

create or replace function public.doc_merge(p_path text, p_patch jsonb) returns void
language plpgsql security invoker set search_path = public as $$
begin
  update public.docs set data = public.jsonb_deep_merge(data, p_patch) where path = p_path;
  if not found then raise exception 'not found: %', p_path; end if;
end $$;

-- ---------- who may read / write ----------
drop policy if exists gl_read on public.docs;
drop policy if exists gl_insert on public.docs;
drop policy if exists gl_update on public.docs;
drop policy if exists gl_delete on public.docs;

create policy gl_read on public.docs for select to authenticated using (
  case
    when col = 'office' then true
    else uid = auth.uid()::text or public.gl_staff()
  end);
create policy gl_insert on public.docs for insert to authenticated with check (
  case
    when col = 'office' then public.gl_staff()
    when col in ('members','att','leave','photos') then uid = auth.uid()::text or public.gl_staff()
    else false
  end);
create policy gl_update on public.docs for update to authenticated using (
  case
    when col = 'office' then public.gl_staff()
    else uid = auth.uid()::text or public.gl_staff()
  end);
create policy gl_delete on public.docs for delete to authenticated using (
  case
    when col = 'leave' then public.gl_staff() or (uid = auth.uid()::text and data->>'status' = 'pending')
    when col = 'members' then public.gl_owner()
    else public.gl_staff()
  end);

grant usage on schema public to authenticated;
grant select, insert, update, delete on public.docs to authenticated;
grant execute on function public.doc_merge(text, jsonb), public.gl_am_owner(), public.gl_role(), public.gl_staff(), public.gl_owner(),
  public.gl_my_email(), public.gl_owner_email(), public.jsonb_deep_merge(jsonb, jsonb),
  public.jsonb_keep(jsonb, jsonb, text[]), public.gl_dist(float8, float8, float8, float8), public.gl_near(jsonb) to authenticated;
revoke all on public.docs from anon;

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'docs') then
    alter publication supabase_realtime add table public.docs;
  end if;
end $$;

-- default settings (kept if already set)
insert into public.docs (path, data) values ('office/settings',
  '{"start":"10:00","end":"18:00","grace":0,"breakMin":60,"lat":14.5853,"lng":121.0613,"radius":300}'::jsonb)
on conflict (path) do nothing;

-- Philippine holidays 2027 (please check the official proclamation and edit in the app)
insert into public.docs (path, data) values ('office/holidays', '{"list":[
 {"date":"2027-01-01","name":"New Year''s Day","type":"regular"},
 {"date":"2027-02-06","name":"Chinese New Year","type":"special"},
 {"date":"2027-02-25","name":"EDSA Revolution Anniversary","type":"special"},
 {"date":"2027-03-25","name":"Maundy Thursday","type":"regular"},
 {"date":"2027-03-26","name":"Good Friday","type":"regular"},
 {"date":"2027-03-27","name":"Black Saturday","type":"special"},
 {"date":"2027-04-09","name":"Araw ng Kagitingan","type":"regular"},
 {"date":"2027-05-01","name":"Labor Day","type":"regular"},
 {"date":"2027-06-12","name":"Independence Day","type":"regular"},
 {"date":"2027-08-21","name":"Ninoy Aquino Day","type":"special"},
 {"date":"2027-08-30","name":"National Heroes Day","type":"regular"},
 {"date":"2027-11-01","name":"All Saints'' Day","type":"special"},
 {"date":"2027-11-30","name":"Bonifacio Day","type":"regular"},
 {"date":"2027-12-08","name":"Immaculate Conception","type":"special"},
 {"date":"2027-12-24","name":"Christmas Eve","type":"special"},
 {"date":"2027-12-25","name":"Christmas Day","type":"regular"},
 {"date":"2027-12-30","name":"Rizal Day","type":"regular"},
 {"date":"2027-12-31","name":"Last Day of the Year","type":"special"}
]}'::jsonb) on conflict (path) do nothing;

-- ===================== Office iPad (kiosk) =====================
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

-- PINs are stored only as a hash, in their own table that nobody can read from the app
create table if not exists public.pins (
  uid text primary key, hash text not null, fails int not null default 0, locked_until timestamptz
);
alter table public.pins enable row level security;
revoke all on public.pins from anon, authenticated;

-- an employee sets their own 4-digit PIN
create or replace function public.set_my_pin(p_pin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_pin !~ '^[0-9]{4}$' then raise exception 'pin must be 4 digits'; end if;
  insert into public.pins(uid, hash) values (auth.uid()::text, extensions.crypt(p_pin, extensions.gen_salt('bf')))
  on conflict (uid) do update set hash = excluded.hash, fails = 0, locked_until = null;
  update public.docs set data = data || '{"hasPin":true}'::jsonb where path = 'members/' || auth.uid()::text;
end $$;

-- an admin resets someone's PIN
create or replace function public.set_pin_for(p_uid text, p_pin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.gl_staff() then raise exception 'not allowed'; end if;
  if p_pin !~ '^[0-9]{4}$' then raise exception 'pin must be 4 digits'; end if;
  insert into public.pins(uid, hash) values (p_uid, extensions.crypt(p_pin, extensions.gen_salt('bf')))
  on conflict (uid) do update set hash = excluded.hash, fails = 0, locked_until = null;
  update public.docs set data = data || '{"hasPin":true}'::jsonb where path = 'members/' || p_uid;
end $$;

-- what the iPad may see: names and today's in/out only
create or replace function public.kiosk_roster() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d text := to_char(now() at time zone 'Asia/Manila', 'YYYY-MM-DD');
begin
  if coalesce(public.gl_role(), '') <> 'kiosk' then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'uid', m.uid, 'name', m.data->>'name', 'pin', coalesce((m.data->>'hasPin')::boolean, false),
      'in', a.data->'in'->'at', 'out', a.data->'out'->'at') order by m.data->>'name')
    from public.docs m left join public.docs a on a.path = 'att/' || d || '_' || m.uid
    where m.col = 'members' and m.data->>'role' in ('employee','admin')
      and coalesce((m.data->>'active')::boolean, true)), '[]'::jsonb);
end $$;

-- punch on the iPad: checks the PIN (5 wrong tries = locked 5 minutes), saves the photo and the time
create or replace function public.kiosk_punch(p_uid text, p_pin text, p_photo text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d text := to_char(now() at time zone 'Asia/Manila', 'YYYY-MM-DD'); p record; a jsonb; pid text; kind text;
begin
  if coalesce(public.gl_role(), '') <> 'kiosk' then raise exception 'not allowed'; end if;
  select * into p from public.pins where uid = p_uid;
  if p is null then raise exception 'no pin'; end if;
  if p.locked_until is not null and p.locked_until > now() then return jsonb_build_object('error','locked'); end if;
  if p.hash <> extensions.crypt(p_pin, p.hash) then
    update public.pins set
      locked_until = case when fails + 1 >= 5 then now() + interval '5 minutes' else null end,
      fails = case when fails + 1 >= 5 then 0 else fails + 1 end where uid = p_uid;
    return jsonb_build_object('error', case when p.fails + 1 >= 5 then 'locked' else 'wrong pin' end);
  end if;
  update public.pins set fails = 0, locked_until = null where uid = p_uid;
  if p_photo is null or p_photo !~ '^data:image/(jpeg|png);base64,' or length(p_photo) > 400000 then raise exception 'photo needed'; end if;
  pid := md5(random()::text || clock_timestamp()::text);
  insert into public.docs(path, data) values ('photos/' || pid, jsonb_build_object('uid', p_uid, 'img', p_photo, 'at', (extract(epoch from now()) * 1000)::bigint));
  select data into a from public.docs where path = 'att/' || d || '_' || p_uid;
  if a is null or a->'in' is null then
    kind := 'in';
    insert into public.docs(path, data) values ('att/' || d || '_' || p_uid,
      jsonb_build_object('uid', p_uid, 'date', d, 'in', jsonb_build_object('photo', pid, 'via', 'kiosk', 'near', true)))
    on conflict (path) do update set data = public.docs.data || jsonb_build_object('in', jsonb_build_object('photo', pid, 'via', 'kiosk', 'near', true));
  elsif a->'out' is null then
    kind := 'out';
    update public.docs set data = data || jsonb_build_object('out', jsonb_build_object('photo', pid, 'via', 'kiosk', 'near', true))
    where path = 'att/' || d || '_' || p_uid;
  else raise exception 'already done';
  end if;
  select data into a from public.docs where path = 'att/' || d || '_' || p_uid;
  return jsonb_build_object('kind', kind, 'at', a->kind->'at');
end $$;

revoke all on function public.set_pin_for(text, text), public.kiosk_punch(text, text, text), public.kiosk_roster(), public.set_my_pin(text) from public, anon;
grant execute on function public.set_my_pin(text), public.set_pin_for(text, text), public.kiosk_roster(), public.kiosk_punch(text, text, text) to authenticated;

-- the owner may turn an account into the office iPad ("kiosk"); kiosk accounts read nothing else
