-- 패치 (12/14 오후 이후): 평일 운동… + 구장 사용권 잔여 + 카풀 선착순 대기·게스트 카풀 + 회비 QR 송금·캡처 자동 확인 + 회비 정상 운영(총무만 면제) + 결제안 본인 결재 자동 승인
-- 그 전 패치(추천인·연말 시상·게스트 링크 등)는 이미 적용됨. 여러 번 실행해도 안전합니다.
-- 처음부터 새로 설치할 때는 setup.sql → setup2.sql → setup3.sql → rules.sql 순서로 실행하세요.
-- 평일 운동(회원 모집): 회원 누구나 등록 · 갈게요/못 가요 · 모집 인원 · 시작 2시간 전 참여자 알림
-- 정식 경기와 별개 — 연말 시상·MVP·출석 순위에 들어가지 않음. 비용은 운영진에게 따로 (장부에 넣지 않음)
create table if not exists meetups(
 id bigint generated always as identity primary key, title text not null, starts_at timestamptz not null, place text default '',
 cap int, memo text default '', by_id bigint references members(id) on delete set null, by_name text,
 canceled boolean default false, pre_sent boolean default false, created_at timestamptz default now());
create table if not exists meetup_rsvps(
 meetup_id bigint references meetups(id) on delete cascade, member_id bigint references members(id) on delete cascade,
 status text not null, at timestamptz default now(), primary key(meetup_id, member_id));
alter table meetups enable row level security;
alter table meetup_rsvps enable row level security;

create or replace function meetups(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members; staff boolean; x meetups; t timestamptz; n int; ids bigint[];
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
  where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 staff := me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false);

 if p_action = 'list' then
  return jsonb_build_object('list', coalesce((select jsonb_agg(jsonb_build_object('id',u.id,'title',u.title,'starts_at',u.starts_at,'place',u.place,'cap',u.cap,
    'by_name',u.by_name,'canceled',u.canceled,'past',u.starts_at < now() - interval '3 hours',
    'yes',(select count(*) from meetup_rsvps r where r.meetup_id=u.id and r.status='참석'),
    'mine',(select status from meetup_rsvps r where r.meetup_id=u.id and r.member_id=me.id)) order by u.starts_at)
   from meetups u where u.starts_at > now() - interval '120 days' and u.starts_at < now() + interval '120 days'),'[]'::jsonb));
 end if;

 if p_action <> 'save' then
  select * into x from meetups where id = (p_d->>'id')::bigint;
  if x.id is null then return _err('없는 일정입니다'); end if;
 end if;

 if p_action = 'get' then
  return jsonb_build_object('m', to_jsonb(x) - 'pre_sent', 'owner', x.by_id = me.id, 'staff', staff,
   'mine', (select status from meetup_rsvps where meetup_id=x.id and member_id=me.id),
   'yes', coalesce((select jsonb_agg(jsonb_build_object('name',m.name,'photo',m.photo) order by r.at) from meetup_rsvps r join members m on m.id=r.member_id where r.meetup_id=x.id and r.status='참석'),'[]'::jsonb),
   'no', coalesce((select jsonb_agg(m.name order by r.at) from meetup_rsvps r join members m on m.id=r.member_id where r.meetup_id=x.id and r.status='불참'),'[]'::jsonb));
 end if;

 if p_action = 'save' then
  if me.role = '게스트' then return _err('게스트는 이용할 수 없습니다'); end if;
  t := nullif(p_d->>'starts_at','')::timestamptz;
  if coalesce(trim(p_d->>'title'),'') = '' or t is null then return _err('제목과 날짜·시간을 넣어 주세요'); end if;
  if t < now() - interval '1 hour' then return _err('지난 시간으로는 만들 수 없어요'); end if;
  n := nullif(p_d->>'cap','')::int; if n is not null and (n < 2 or n > 60) then return _err('모집 인원은 2~60명'); end if;
  if nullif(p_d->>'id','') is null then
   insert into meetups(title,starts_at,place,cap,memo,by_id,by_name) values(left(trim(p_d->>'title'),40), t, left(coalesce(p_d->>'place',''),300), n, left(coalesce(p_d->>'memo',''),300), me.id, me.name) returning * into x;
   insert into meetup_rsvps(meetup_id,member_id,status) values(x.id, me.id, '참석');
   if coalesce((p_d->>'notify')::boolean, true) then
    perform _notify(array(select unnest(_ids(null)) except select me.id), '🏃 평일 운동 모집: '||x.title,
     to_char(x.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' · '||coalesce(nullif(x.place,''),'장소 미정')||' · 모집 '||me.name, '#/meetup/'||x.id);
   end if;
  else
   select * into x from meetups where id=(p_d->>'id')::bigint;
   if x.id is null or (x.by_id <> me.id and not staff) then return _err('모집한 사람만 고칠 수 있습니다'); end if;
   update meetups set title=left(trim(p_d->>'title'),40), starts_at=t, place=left(coalesce(p_d->>'place',''),300), cap=n, memo=left(coalesce(p_d->>'memo',''),300),
    pre_sent = case when t <> x.starts_at then false else pre_sent end where id=x.id returning * into x;
   ids := array(select member_id from meetup_rsvps where meetup_id=x.id and status='참석' and member_id <> me.id);
   perform _notify(ids, '평일 운동 내용 변경: '||x.title, to_char(x.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' · '||coalesce(nullif(x.place,''),'장소 미정'), '#/meetup/'||x.id);
  end if;
  return jsonb_build_object('ok',true,'id',x.id);
 end if;

 if p_action = 'rsvp' then
  if x.canceled then return _err('취소된 일정입니다'); end if;
  if x.starts_at < now() - interval '3 hours' then return _err('지난 일정입니다'); end if;
  if p_d->>'status' not in ('참석','불참') then return _err('잘못된 선택'); end if;
  if p_d->>'status' = '참석' and x.cap is not null and not exists(select 1 from meetup_rsvps where meetup_id=x.id and member_id=me.id and status='참석')
     and (select count(*) from meetup_rsvps where meetup_id=x.id and status='참석') >= x.cap then return _err('모집 인원이 다 찼어요'); end if;
  insert into meetup_rsvps(meetup_id,member_id,status) values(x.id, me.id, p_d->>'status')
   on conflict(meetup_id,member_id) do update set status=excluded.status, at=now();
  if p_d->>'status' = '참석' and x.by_id is not null and x.by_id <> me.id then perform _notify(array[x.by_id], x.title||' · 참여', me.name||'님이 참여해요', '#/meetup/'||x.id); end if;
  return jsonb_build_object('ok',true);
 end if;

 if p_action in ('cancel','remind') then
  if x.by_id is distinct from me.id and not staff then return _err('모집한 사람만 할 수 있습니다'); end if;
  ids := array(select member_id from meetup_rsvps where meetup_id=x.id and status='참석' and member_id <> me.id);
  if p_action = 'cancel' then
   update meetups set canceled = true where id=x.id;
   perform _notify(ids, '평일 운동 취소: '||x.title, to_char(x.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' 일정이 취소되었어요'||coalesce(' · '||nullif(trim(p_d->>'reason'),''),''), '#/meetup/'||x.id);
  else
   perform _notify(ids, '📣 '||x.title, left(coalesce(nullif(trim(p_d->>'msg'),''),'모집한 사람이 알림을 보냈어요'),150), '#/meetup/'||x.id);
  end if;
  return jsonb_build_object('ok',true,'n',cardinality(ids));
 end if;

 if p_action = 'del' then
  if x.by_id is distinct from me.id and not staff then return _err('모집한 사람이나 운영진만 지울 수 있습니다'); end if;
  delete from meetups where id=x.id; return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function meetups(text,text,jsonb) to anon, authenticated;

-- 시작 2시간 전 참여자 알림 (10분마다)
create or replace function _meetup_tick() returns void language plpgsql security definer set search_path=public as $$
declare x meetups;
begin
 for x in select * from meetups where not canceled and not pre_sent and starts_at > now() and starts_at <= now() + interval '2 hours' loop
  perform _notify(array(select member_id from meetup_rsvps where meetup_id=x.id and status='참석'), '⏰ 곧 시작: '||x.title,
   to_char(x.starts_at at time zone 'Asia/Shanghai','HH24:MI')||' · '||coalesce(nullif(x.place,''),'장소 미정'), '#/meetup/'||x.id);
  update meetups set pre_sent = true where id=x.id;
 end loop;
exception when others then null;
end $$;
revoke all on function _meetup_tick() from public, anon, authenticated;
do $cron3$ begin
 create extension if not exists pg_cron with schema pg_catalog;
 perform cron.schedule('wkfc-meetup', '*/10 * * * *', 'select public._meetup_tick()');
exception when others then raise notice '평일 운동 알림 예약 실패: %', sqlerrm;
end $cron3$;

-- 구장 사용권: 구장 결제 때 '몇 회분'인지 기록 → 그 구장에서 치른 경기(취소 제외)마다 1회 차감 → 결산에 남은 횟수
-- 결제안이 지급완료일 때부터 반영(진행 중은 '결제 진행 중'으로 따로 표시, 반려는 무시). 기존 카드 잔여는 직접 등록
create table if not exists venue_packs(
 id bigint generated always as identity primary key, venue_id bigint references venues(id) on delete cascade,
 cnt int not null, note text default '', pay_id bigint references pays(id) on delete cascade, at date default (now() at time zone 'Asia/Shanghai')::date,
 by_name text, created_at timestamptz default now());
alter table venue_packs enable row level security;

create or replace function vc(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members; can boolean; vid bigint; y int; mo int; ps timestamptz; pe timestamptz; nm text;
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
  where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 can := me.role in ('회장','총무') or coalesce(me.dev,false);

 if p_action = 'list' then
  y := coalesce(nullif(p_d->>'year','')::int, extract(year from now() at time zone 'Asia/Shanghai')::int);
  mo := coalesce(nullif(p_d->>'month','')::int, 0);
  ps := make_timestamptz(y, greatest(mo,1), 1, 0, 0, 0, 'Asia/Shanghai');
  pe := case when mo > 0 then ps + interval '1 month' else make_timestamptz(y+1,1,1,0,0,0,'Asia/Shanghai') end;
  return jsonb_build_object('can', can, 'venues', coalesce((select jsonb_agg(name order by updated_at desc) from venues),'[]'::jsonb),
   'list', coalesce((select jsonb_agg(z order by z->>'name') from (
    with pk as (select k.*, coalesce((p.paid_at at time zone 'Asia/Shanghai')::date, k.at) eff,
       case when k.pay_id is null or p.status = '지급완료' then 'ok' when p.status = '반려' or p.id is null then 'no' else 'wait' end st
      from venue_packs k left join pays p on p.id = k.pay_id),
     v as (select v.id, v.name, (select min(eff) from pk where pk.venue_id=v.id and st='ok') st_at from venues v where exists(select 1 from venue_packs k where k.venue_id=v.id)),
     mm as (select v.id mvid, x.starts_at from v join matches x on trim(x.venue) = v.name and not coalesce(x.canceled,false) and x.starts_at <= now()
       and v.st_at is not null and (x.starts_at at time zone 'Asia/Shanghai')::date >= v.st_at)
    select jsonb_build_object('id', v.id, 'name', v.name,
      'bought', coalesce((select sum(cnt) from pk where venue_id=v.id and st='ok'),0),
      'pending', coalesce((select sum(cnt) from pk where venue_id=v.id and st='wait'),0),
      'used', (select count(*) from mm where mm.mvid=v.id),
      'remain', coalesce((select sum(cnt) from pk where venue_id=v.id and st='ok'),0) - (select count(*) from mm where mm.mvid=v.id),
      'p_bought', coalesce((select sum(cnt) from pk where venue_id=v.id and st='ok' and eff >= (ps at time zone 'Asia/Shanghai')::date and eff < (pe at time zone 'Asia/Shanghai')::date),0),
      'p_used', (select count(*) from mm where mm.mvid=v.id and starts_at >= ps and starts_at < pe),
      'uses', coalesce((select jsonb_agg((mm.starts_at at time zone 'Asia/Shanghai')::date order by mm.starts_at) from mm where mm.mvid=v.id),'[]'::jsonb),
      'packs', coalesce((select jsonb_agg(jsonb_build_object('id',pk.id,'cnt',pk.cnt,'note',pk.note,'at',pk.eff,'st',pk.st,'pay_id',pk.pay_id) order by pk.eff desc, pk.id desc) from pk where venue_id=v.id),'[]'::jsonb)) z
    from v) q),'[]'::jsonb));
 end if;
 if p_action = 'forPay' then
  return jsonb_build_object('can', can, 'list', coalesce((select jsonb_agg(jsonb_build_object('id',k.id,'venue',v.name,'cnt',k.cnt)) from venue_packs k join venues v on v.id=k.venue_id where k.pay_id=(p_d->>'pay_id')::bigint),'[]'::jsonb),
   'venues', coalesce((select jsonb_agg(name order by updated_at desc) from venues),'[]'::jsonb));
 end if;
 if p_action = 'add' then
  if not (can or (nullif(p_d->>'pay_id','') is not null and exists(select 1 from pays where id=(p_d->>'pay_id')::bigint and applicant_id=me.id))) then return _err('회장·총무만 등록할 수 있습니다'); end if;
  nm := left(trim(coalesce(p_d->>'venue','')),60);
  if nm = '' or coalesce(nullif(p_d->>'cnt','')::int,0) = 0 or abs((p_d->>'cnt')::int) > 200 then return _err('구장과 횟수를 확인해 주세요'); end if;
  insert into venues(name) values(nm) on conflict(name) do update set updated_at=now() returning id into vid;
  insert into venue_packs(venue_id,cnt,note,pay_id,at,by_name) values(vid, (p_d->>'cnt')::int, left(coalesce(p_d->>'note',''),60), nullif(p_d->>'pay_id','')::bigint,
   coalesce(nullif(p_d->>'at','')::date, (now() at time zone 'Asia/Shanghai')::date), me.name);
  return jsonb_build_object('ok',true);
 end if;
 if p_action = 'del' then
  if not can then return _err('회장·총무만 지울 수 있습니다'); end if;
  delete from venue_packs where id=(p_d->>'id')::bigint; return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function vc(text,text,jsonb) to anon, authenticated;

-- 카풀 선착순 대기: 만석인 차에 대기 → 자리가 나면 대기 순서대로 자동 탑승
-- 링크로 신청한 게스트도 카풀 요청 가능(운전자가 태우기) · 게스트도 한 자리로 셈
alter table ride_pax add column if not exists wait_ride bigint references rides(id) on delete set null;
create table if not exists guest_regs(id bigint generated always as identity primary key, match_id bigint references matches(id) on delete cascade, name text not null, contact text, note text, cancel_key uuid default gen_random_uuid(), created_at timestamptz default now());
alter table guest_regs add column if not exists ride_want boolean default false;
alter table guest_regs add column if not exists pickup text default '';
alter table guest_regs add column if not exists ride_id bigint references rides(id) on delete set null;
create or replace function _ride_used(p_rid bigint) returns int language sql stable security definer set search_path=public as $$
 select ((select count(*) from ride_pax where ride_id=p_rid) + (select count(*) from guest_regs where ride_id=p_rid))::int $$;
revoke all on function _ride_used(bigint) from public, anon, authenticated;
create or replace function _ride_fill(p_rid bigint) returns void
language plpgsql security definer set search_path=public as $$
declare r rides; x ride_pax; d text;
begin
 select * into r from rides where id=p_rid; if r.id is null then return; end if;
 d := (select name from members where id=r.driver_id);
 loop
  exit when _ride_used(r.id) >= r.seats;
  select * into x from ride_pax where wait_ride=r.id and ride_id is null order by at limit 1 for update;
  exit when x.member_id is null;
  update ride_pax set ride_id=r.id, wait_ride=null, at=now() where match_id=x.match_id and member_id=x.member_id;
  perform _notify(array[x.member_id], '🚗 카풀 자동 탑승', '자리가 나서 '||d||'님 차에 탔어요'||case when r.depart<>'' then ' · '||r.depart||' 출발' else '' end, '#/match/'||r.match_id);
  perform _notify(array[r.driver_id], '카풀 탑승 (대기 순서)', (select name from members where id=x.member_id)||'님이 탔어요 · 픽업: '||coalesce(x.pickup,''), '#/match/'||r.match_id);
 end loop;
end $$;
revoke all on function _ride_fill(bigint) from public, anon, authenticated;
create or replace function ride(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; mid bigint; rid bigint; r rides; n int; who bigint; t text; old bigint; w boolean;
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
 where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 p_d := coalesce(p_d,'{}'); mid := nullif(p_d->>'match_id','')::bigint;

 if p_action = 'meCar' then
 -- 내 차량(없애려면 car=null)과 기본 픽업 위치
 if p_d ? 'car' then
 if jsonb_typeof(p_d->'car') = 'object' then
 n := coalesce(nullif(p_d#>>'{car,seats}','')::int, 3);
 if n not between 1 and 8 then return _err('태울 인원은 1~8명'); end if;
 update members set car = jsonb_build_object('model', left(trim(coalesce(p_d#>>'{car,model}','')),40), 'plate', left(trim(coalesce(p_d#>>'{car,plate}','')),20), 'seats', n,
 'areas', coalesce((select jsonb_agg(left(trim(a#>>'{}'),30)) from jsonb_array_elements(coalesce(p_d#>'{car,areas}','[]')) a where trim(a#>>'{}') <> ''),'[]'::jsonb)) where id = me.id;
 else update members set car = null where id = me.id; end if;
 end if;
 if p_d ? 'pickup' then update members set pickup = left(trim(coalesce(p_d->>'pickup','')),120) where id = me.id; end if;
 return jsonb_build_object('ok',true);
 end if;

 if mid is null or not exists(select 1 from matches where id=mid) then return _err('경기를 찾을 수 없습니다'); end if;
 -- 참석이 아닌 사람의 탑승·운행은 정리 (출책을 불참으로 바꾼 경우)
 delete from ride_pax x where x.match_id=mid and not exists(select 1 from attends a where a.match_id=mid and a.member_id=x.member_id and a.status='참석');
 for r in select * from rides where match_id=mid and not exists(select 1 from attends a where a.match_id=mid and a.member_id=rides.driver_id and a.status='참석') loop
 perform _notify(array(select member_id from ride_pax where ride_id=r.id), '카풀 운행 취소', (select name from members where id=r.driver_id)||'님 차 운행이 취소되어 픽업 요청으로 바뀌었어요', '#/match/'||mid);
 update ride_pax set ride_id=null where ride_id=r.id; delete from rides where id=r.id;
 end loop;
 perform _ride_fill(id) from rides where match_id=mid;

 if p_action = 'list' then
 return jsonb_build_object(
 'rides', coalesce((select jsonb_agg(jsonb_build_object('id',rd.id,'driver_id',rd.driver_id,'driver',d.name,'photo',d.photo,'model',d.car->>'model','plate',d.car->>'plate',
 'depart',rd.depart,'seats',rd.seats,'areas',rd.areas,
 'pax', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at) from ride_pax x join members m on m.id=x.member_id where x.ride_id=rd.id),'[]'::jsonb),
 'wait', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at) from ride_pax x join members m on m.id=x.member_id where x.wait_ride=rd.id and x.ride_id is null),'[]'::jsonb),
 'gpax', coalesce((select jsonb_agg(jsonb_build_object('gid',g.id,'name',g.name,'pickup',g.pickup,'contact',case when rd.driver_id=me.id or me.role in ('회장','부회장','총무','감독','코치') then g.contact end) order by g.id) from guest_regs g where g.ride_id=rd.id),'[]'::jsonb)) order by rd.created_at)
 from rides rd join members d on d.id=rd.driver_id where rd.match_id=mid),'[]'::jsonb),
 'reqs', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at)
 from ride_pax x join members m on m.id=x.member_id where x.match_id=mid and x.ride_id is null and x.wait_ride is null),'[]'::jsonb),
 'greqs', coalesce((select jsonb_agg(jsonb_build_object('gid',g.id,'name',g.name,'pickup',g.pickup,'at',g.created_at) order by g.created_at) from guest_regs g where g.match_id=mid and g.ride_want and g.ride_id is null),'[]'::jsonb),
 'car', me.car, 'pickup', coalesce(me.pickup,''),
 'going', exists(select 1 from attends a where a.match_id=mid and a.member_id=me.id and a.status='참석'));
 end if;

 if exists(select 1 from matches where id=mid and (coalesce(canceled,false) or starts_at < now() - interval '3 hours')) then return _err('지난 경기이거나 취소된 경기입니다'); end if;
 if not exists(select 1 from attends a where a.match_id=mid and a.member_id=me.id and a.status='참석') then return _err('먼저 출책에서 참석을 눌러 주세요'); end if;

 if p_action = 'open' then
 n := coalesce(nullif(p_d->>'seats','')::int, (me.car->>'seats')::int, 3);
 if n not between 1 and 8 then return _err('태울 인원은 1~8명'); end if;
 delete from ride_pax where match_id=mid and member_id=me.id;  -- 운전하면 내 탑승 요청은 정리
 insert into rides(match_id, driver_id, depart, seats, areas)
 values(mid, me.id, left(trim(coalesce(p_d->>'depart','')),20), n,
 coalesce((select jsonb_agg(left(trim(a#>>'{}'),30)) from jsonb_array_elements(coalesce(p_d->'areas', me.car->'areas', '[]')) a where trim(a#>>'{}') <> ''),'[]'::jsonb))
 on conflict(match_id, driver_id) do update set depart=excluded.depart, seats=excluded.seats, areas=excluded.areas;
 if (select _ride_used(id) from rides where match_id=mid and driver_id=me.id) > n then return _err('이미 탄 사람이 더 많아요. 먼저 내리기를 해 주세요'); end if;
 perform _ride_fill(id) from rides where match_id=mid and driver_id=me.id;
 return jsonb_build_object('ok',true);
 elsif p_action = 'close' then
 select * into r from rides where match_id=mid and driver_id=me.id;
 if r.id is null then return jsonb_build_object('ok',true); end if;
 perform _notify(array(select member_id from ride_pax where ride_id=r.id or wait_ride=r.id), '카풀 운행 취소', me.name||'님 차 운행이 취소되어 픽업 요청으로 바뀌었어요. 다른 차를 골라 주세요', '#/match/'||mid);
 update ride_pax set ride_id=null, wait_ride=null where ride_id=r.id or wait_ride=r.id; delete from rides where id=r.id;
 return jsonb_build_object('ok',true);
 elsif p_action = 'join' then
 -- ride_id 있으면 그 차에 탑승, 없으면 픽업 요청만
 rid := nullif(p_d->>'ride_id','')::bigint;
 if exists(select 1 from rides where match_id=mid and driver_id=me.id) then return _err('운전자는 다른 차에 탈 수 없어요 (먼저 운행 취소)'); end if;
 t := left(trim(coalesce(nullif(p_d->>'pickup',''), me.pickup, '')),120);
 if t = '' then return _err('픽업 위치를 적어 주세요'); end if;
 select ride_id into old from ride_pax where match_id=mid and member_id=me.id;
 w := false;
 if rid is not null then
 select * into r from rides where id=rid and match_id=mid for update;
 if r.id is null then return _err('운행이 취소된 차입니다'); end if;
 if old is distinct from rid and _ride_used(rid) - (select count(*) from ride_pax where ride_id=rid and member_id=me.id) >= r.seats then
  if not coalesce((p_d->>'wait')::boolean,false) then return _err('자리가 다 찼어요 · 대기 신청을 해 주세요'); end if;
  w := true;
 end if;
 end if;
 if old is not distinct from rid and rid is not null then
  update ride_pax set pickup=t where match_id=mid and member_id=me.id; return jsonb_build_object('ok',true);
 end if;
 insert into ride_pax(match_id, member_id, ride_id, wait_ride, pickup) values(mid, me.id, case when w then null else rid end, case when w then rid end, t)
 on conflict(match_id, member_id) do update set ride_id=excluded.ride_id, wait_ride=excluded.wait_ride, pickup=excluded.pickup, at=now();
 if old is not null and old is distinct from rid then perform _ride_fill(old); end if;
 if w then perform _notify(array[r.driver_id], '카풀 대기', me.name||'님이 대기를 신청했어요 · 자리가 나면 순서대로 자동 탑승', '#/match/'||mid);
  return jsonb_build_object('ok',true,'wait',(select count(*) from ride_pax where wait_ride=rid and ride_id is null));
 elsif rid is not null then perform _notify(array[r.driver_id], '카풀 탑승', me.name||'님이 탔어요 · 픽업: '||t, '#/match/'||mid);
 else perform _notify(array(select driver_id from rides where match_id=mid), '픽업 요청', me.name||'님이 픽업을 요청했어요 · '||t, '#/match/'||mid); end if;
 return jsonb_build_object('ok',true);
 elsif p_action = 'leave' then
 select rd.driver_id, rd.id into who, old from ride_pax x join rides rd on rd.id=x.ride_id where x.match_id=mid and x.member_id=me.id;
 delete from ride_pax where match_id=mid and member_id=me.id;
 if who is not null then perform _notify(array[who], '카풀 하차', me.name||'님이 탑승을 취소했어요', '#/match/'||mid); perform _ride_fill(old); end if;
 return jsonb_build_object('ok',true);
 elsif p_action in ('kick','pick','gpick','gdrop') then
 -- 운전자: 탑승자 내리기(픽업 요청으로 되돌림) / 픽업 요청자 태우기
 select * into r from rides where match_id=mid and driver_id=me.id for update;
 if r.id is null then return _err('먼저 이번 경기 운행을 켜 주세요'); end if;
 who := nullif(p_d->>'member_id','')::bigint;
 if p_action = 'gpick' then
  if _ride_used(r.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
  update guest_regs set ride_id=r.id where id=(p_d->>'gid')::bigint and match_id=mid and ride_want and ride_id is null;
  if not found then return _err('이미 다른 차에 배정된 게스트예요'); end if;
  return jsonb_build_object('ok',true,'contact',(select contact from guest_regs where id=(p_d->>'gid')::bigint));
 elsif p_action = 'gdrop' then
  update guest_regs set ride_id=null where id=(p_d->>'gid')::bigint and ride_id=r.id;
  perform _ride_fill(r.id); return jsonb_build_object('ok',true);
 elsif p_action = 'kick' then
 t := left(trim(coalesce(p_d->>'reason','')),80);
 if t = '' then return _err('내리는 사유를 적어 주세요'); end if;
 update ride_pax set ride_id=null, wait_ride=null where match_id=mid and member_id=who and ride_id=r.id;
 if found then perform _notify(array[who], '카풀 하차', me.name||'님 차에서 내려졌어요 · 사유: '||t||' · 다른 차를 골라 주세요', '#/match/'||mid); perform _ride_fill(r.id); end if;
 else
 if _ride_used(r.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
 update ride_pax set ride_id=r.id, at=now() where match_id=mid and member_id=who and ride_id is null and wait_ride is null;
 if not found then return _err('이미 다른 차에 탔어요'); end if;
 perform _notify(array[who], '카풀 확정', me.name||'님 차로 픽업해요'||case when r.depart<>'' then ' · '||r.depart||' 출발' else '' end, '#/match/'||mid);
 end if;
 return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function ride(text,text,jsonb) to anon, authenticated;

-- 회비 QR 송금 + 캡처 자동 확인: 회원이 총무 QR로 송금 → 송금 완료 캡처 첨부 → 받는 사람·금액·시간·거래번호가 맞으면 자동 납부 처리
-- 안 맞으면 총무 확인 대기. QR·받는 사람 이름은 회장·총무가 설정 (config 'payqr')
create table if not exists dues_claims(
 id bigint generated always as identity primary key, member_id bigint references members(id) on delete cascade,
 ym text not null, kind text default '월', amount numeric, image text, order_no text, paid_time timestamptz, ocr text default '',
 checks jsonb default '{}', status text default '대기', reason text default '', pay_id bigint, decided_by text, decided_at timestamptz, created_at timestamptz default now());
create unique index if not exists dues_claims_order on dues_claims(order_no) where order_no is not null and status <> '반려';
alter table dues_claims enable row level security;

create or replace function _dues_apply(c dues_claims, by_name text) returns void
language plpgsql security definer set search_path=public as $$
declare pid bigint; nm text := (select name from members where id=c.member_id);
begin
 if c.kind = '연납' then
  if exists(select 1 from dues where member_id=c.member_id and ym=left(c.ym,4)) then return; end if;
  insert into pays(type,title,category,amount,reason,status,applicant,paid_at,who)
   values('수입', left(c.ym,4)||'년 연회비(일시납) · '||nm, '회비', c.amount, 'QR 송금 캡처 확인 ('||by_name||')', '지급완료', by_name, now(), nm) returning id into pid;
  insert into dues(member_id,ym,status,amount,paid_at,by_name,pay_id) values(c.member_id, left(c.ym,4), '연납', c.amount, now(), by_name, pid);
 else
  if exists(select 1 from dues where member_id=c.member_id and ym=c.ym and status='납부') then return; end if;
  insert into pays(type,title,category,amount,reason,status,applicant,paid_at,who)
   values('수입', split_part(c.ym,'-',1)||'년 '||split_part(c.ym,'-',2)::int||'월 회비 · '||nm, '회비', c.amount, 'QR 송금 캡처 확인 ('||by_name||')', '지급완료', by_name, now(), nm) returning id into pid;
  insert into dues(member_id,ym,status,amount,paid_at,by_name,pay_id) values(c.member_id, c.ym, '납부', c.amount, now(), by_name, pid)
   on conflict(member_id,ym) do update set status='납부', amount=excluded.amount, paid_at=now(), by_name=excluded.by_name, pay_id=excluded.pay_id;
 end if;
 update dues_claims set pay_id=pid where id=c.id;
end $$;
revoke all on function _dues_apply(dues_claims, text) from public, anon, authenticated;

create or replace function duespay(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members; can boolean; cfg jsonb; c dues_claims; amt numeric; yamt numeric; cur_ym text; nxt_ym text; opts jsonb; mo int; yr int; t timestamptz; ok_name boolean; ok_amt boolean; ok_time boolean; ok_no boolean; txt text; nm text; to_ids bigint[];
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
  where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 can := me.role in ('회장','총무') or coalesce(me.dev,false);
 cfg := coalesce((select v from config where k='payqr'), '{}'::jsonb);
 amt := coalesce((select (v->>'amount')::numeric from config where k='dues'),0);
 yamt := coalesce((select (v->>'year_amount')::numeric from config where k='dues'),0);
 cur_ym := to_char(now() at time zone 'Asia/Shanghai','YYYY-MM');
 nxt_ym := to_char((now() at time zone 'Asia/Shanghai') + interval '1 month','YYYY-MM');
 mo := split_part(cur_ym,'-',2)::int; yr := split_part(cur_ym,'-',1)::int;
 -- 낼 수 있는 항목: 이번 달·(같은 해) 다음 달 월 회비, 1~6월엔 올해 연납 — 내년 회비는 1월부터 (이미 냈거나 확인 대기 중이면 제외)
 select coalesce(jsonb_agg(o order by n),'[]'::jsonb) into opts from (
  select n, jsonb_build_object('kind',k,'ym',y,'amount',a,'label',l) o from (values
   (1,'월',cur_ym,amt, mo||'월 회비'),
   (2,'월',nxt_ym,amt, case when left(nxt_ym,4)<>left(cur_ym,4) then left(nxt_ym,4)||'년 ' else '' end||split_part(nxt_ym,'-',2)::int||'월 회비'),
   (3,'연납',yr::text,yamt, yr||'년 연납'),
   (4,'연납',(yr+1)::text,yamt, (yr+1)||'년 연납')) v(n,k,y,a,l)
  where a > 0 and (n <> 2 or left(nxt_ym,4) = left(cur_ym,4)) and (n <> 3 or mo <= 6) and n <> 4
   and not exists(select 1 from dues u where u.member_id=me.id and (u.ym = v.y or (v.k='월' and u.ym = left(v.y,4)) or (v.k='연납' and u.ym like v.y||'-%' and false)) and (u.status in ('납부','면제','연납')))
   and not exists(select 1 from dues_claims z where z.member_id=me.id and (z.ym=v.y or (v.k='월' and z.ym=left(v.y,4))) and z.status in ('대기','자동확인','확인'))) q;

 if p_action = 'info' then
  if me.role = '게스트' then return _err('게스트는 이용할 수 없습니다'); end if;
  return jsonb_build_object('exempt', _due(me.id, cur_ym) = '면제대상', 'qr', cfg - 'names', 'names', case when can then cfg->'names' end, 'can', can, 'amount', amt, 'year_amount', yamt, 'ym', cur_ym, 'opts', opts,
   'paid', exists(select 1 from dues u where u.member_id=me.id and (u.ym=cur_ym and u.status in ('납부','면제') or u.ym=left(cur_ym,4))),
   'mine', coalesce((select jsonb_agg(jsonb_build_object('id',q.id,'ym',q.ym,'kind',q.kind,'amount',q.amount,'status',q.status,'reason',q.reason,'at',q.created_at) order by q.id desc) from (select * from dues_claims z where z.member_id=me.id order by z.id desc limit 5) q),'[]'::jsonb));
 end if;

 if p_action = 'claim' then
  if me.role = '게스트' then return _err('게스트는 이용할 수 없습니다'); end if;
  if coalesce(p_d->>'image','') !~ '^https://' then return _err('송금 완료 캡처를 올려 주세요'); end if;
  if _due(me.id, cur_ym) = '면제대상' then return _err('회비 면제 대상이에요'); end if;
  c.kind := case when p_d->>'kind' = '연납' then '연납' else '월' end;
  c.ym := coalesce(nullif(p_d->>'ym',''), cur_ym);
  if not exists(select 1 from jsonb_array_elements(opts) o where o->>'kind' = c.kind and o->>'ym' = c.ym) then return _err('지금 낼 수 없는 항목이에요 (이미 냈거나 확인 대기 중)'); end if;
  c.amount := case when c.kind = '연납' then yamt else amt end;
  if c.amount <= 0 then return _err('회비 금액이 아직 정해지지 않았어요. 총무에게 문의해 주세요'); end if;
  if exists(select 1 from dues_claims x where x.member_id=me.id and x.ym=c.ym and x.status in ('대기','자동확인','확인')) then return _err('이미 이 달 회비 확인 요청이 있어요'); end if;
  txt := left(coalesce(p_d->>'text',''), 3000);
  -- 받는 사람: 설정한 이름(공백·대소문자 무시) 중 하나가 캡처 글자에 있으면 OK
  ok_name := exists(select 1 from jsonb_array_elements_text(coalesce(cfg->'names','[]'::jsonb)) n
    where length(trim(n)) >= 2 and position(lower(regexp_replace(n,'\s','','g')) in lower(regexp_replace(txt,'\s','','g'))) > 0);
  ok_amt := nullif(p_d->>'amount_read','')::numeric = c.amount;
  t := nullif(p_d->>'time_read','')::timestamptz; c.paid_time := t;
  ok_time := t is not null and t > now() - interval '3 days' and t < now() + interval '1 hour';
  c.order_no := nullif(regexp_replace(coalesce(p_d->>'order_no',''),'\D','','g'),'');
  ok_no := c.order_no is not null and length(c.order_no) >= 12 and not exists(select 1 from dues_claims z where z.order_no=c.order_no and z.status <> '반려');
  c.status := case when ok_name and ok_amt and ok_time and ok_no then '자동확인' else '대기' end;
  insert into dues_claims(member_id,ym,kind,amount,image,order_no,paid_time,ocr,checks,status)
   values(me.id, c.ym, c.kind, c.amount, p_d->>'image', case when ok_no then c.order_no end, t, txt,
    jsonb_build_object('name',ok_name,'amount',ok_amt,'time',ok_time,'order',ok_no,'amount_read',p_d->>'amount_read'), c.status) returning * into c;
  to_ids := array(select id from members where approved and left_at is null and role='총무');
  if cardinality(to_ids) = 0 then to_ids := array(select id from members where approved and left_at is null and role='회장'); end if;
  if c.status = '자동확인' then
   perform _dues_apply(c, '자동 확인');
   perform _notify(to_ids, '💰 회비 자동 확인', me.name||' · '||case when c.kind='연납' then c.ym||'년 연납' else split_part(c.ym,'-',2)::int||'월' end||' ¥'||c.amount, '#/dues');
  else
   perform _notify(to_ids, '회비 입금 확인 요청', me.name||' · '||case when c.kind='연납' then c.ym||'년 연납' else split_part(c.ym,'-',2)::int||'월' end||' ¥'||c.amount||' · 캡처를 확인해 주세요', '#/dues');
  end if;
  return jsonb_build_object('ok',true,'status',c.status,'checks',c.checks);
 end if;

 if not can then return _err('회장·총무만 할 수 있습니다'); end if;
 if p_action = 'list' then
  return jsonb_build_object('wait', coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'name',m.name,'ym',d.ym,'kind',d.kind,'amount',d.amount,'image',d.image,'checks',d.checks,'at',d.created_at) order by d.id) from dues_claims d join members m on m.id=d.member_id where d.status='대기'),'[]'::jsonb),
   'auto', coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'name',m.name,'ym',d.ym,'kind',d.kind,'amount',d.amount,'image',d.image,'status',d.status,'at',d.created_at) order by d.id desc) from dues_claims d join members m on m.id=d.member_id
     where d.status in ('자동확인','확인') and d.created_at > now() - interval '45 days'),'[]'::jsonb), 'cfg', cfg);
 end if;
 if p_action = 'decide' then
  select * into c from dues_claims where id=(p_d->>'id')::bigint for update;
  if c.id is null or c.status <> '대기' then return _err('이미 처리된 요청입니다'); end if;
  if coalesce((p_d->>'ok')::boolean,false) then
   update dues_claims set status='확인', decided_by=me.name, decided_at=now() where id=c.id returning * into c;
   perform _dues_apply(c, me.name);
   perform _notify(array[c.member_id], '회비 납부 확인', case when c.kind='연납' then c.ym||'년 연회비' else split_part(c.ym,'-',2)::int||'월 회비' end||' 납부가 확인됐어요', '#/me/dues');
  else
   update dues_claims set status='반려', reason=left(coalesce(nullif(trim(p_d->>'reason'),''),'캡처 확인 불가'),100), decided_by=me.name, decided_at=now() where id=c.id;
   perform _notify(array[c.member_id], '회비 확인 반려', left(coalesce(nullif(trim(p_d->>'reason'),''),'캡처를 확인할 수 없어요'),100)||' · 다시 올려 주세요', '#/dues');
  end if;
  return jsonb_build_object('ok',true);
 end if;
 if p_action = 'setqr' then
  insert into config(k, v) values('payqr', jsonb_build_object('alipay', nullif(p_d->>'alipay',''), 'wechat', nullif(p_d->>'wechat',''),
   'names', coalesce((select jsonb_agg(left(trim(x),40)) from jsonb_array_elements_text(coalesce(p_d->'names','[]'::jsonb)) x where trim(x) <> ''),'[]'::jsonb), 'by', me.name))
   on conflict(k) do update set v = excluded.v;
  return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function duespay(text,text,jsonb) to anon, authenticated;

-- 게스트 신청 화면: 카풀 요청·배정 표시
-- 공개용(로그인 없음): 링크 키로만 접근
create or replace function guest_pub(p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare m matches; g guest_regs; k text := coalesce(p_d->>'key',''); mid bigint; nm text; ct text; nt text; rw boolean; pu text; old bigint;
begin
 if k !~ '^\d{1,12}-[a-z0-9]{10,40}$' then return jsonb_build_object('err','잘못된 링크입니다'); end if;
 mid := split_part(k,'-',1)::bigint;
 select * into m from matches where id = mid and guest_key = split_part(k,'-',2);
 if m.id is null then return jsonb_build_object('err','없거나 닫힌 링크입니다'); end if;
 if p_action = 'get' then
  return jsonb_build_object('m', jsonb_build_object('title',m.title,'opponent',m.opponent,'starts_at',m.starts_at,'venue',m.venue,'address',m.address,
    'format',m.format,'canceled',coalesce(m.canceled,false),'deadline',coalesce(m.deadline,m.starts_at),'open', now() < coalesce(m.deadline,m.starts_at) and not coalesce(m.canceled,false)),
   'yes', (select count(*) from attends where match_id=m.id and status='참석'),
   'guests', (select coalesce(sum(jsonb_array_length(coalesce(guests,'[]'))),0) from attends where match_id=m.id and status='참석') + (select count(*) from guest_regs where match_id=m.id),
   'mine', coalesce((select jsonb_agg(jsonb_build_object('name',gr.name,'ck',gr.cancel_key,'ride_want',gr.ride_want,'pickup',gr.pickup,
     'ride', case when gr.ride_id is not null then (select jsonb_build_object('driver',d.name,'depart',rd.depart,'model',d.car->>'model') from rides rd join members d on d.id=rd.driver_id where rd.id=gr.ride_id) end)) from guest_regs gr where gr.match_id=m.id
     and gr.cancel_key::text in (select jsonb_array_elements_text(case when jsonb_typeof(p_d->'cks')='array' then p_d->'cks' else '[]' end))),'[]'::jsonb));
 end if;
 if p_action = 'join' then
  if coalesce(m.canceled,false) then return jsonb_build_object('err','취소된 경기입니다'); end if;
  if now() >= coalesce(m.deadline,m.starts_at) then return jsonb_build_object('err','신청이 마감되었습니다'); end if;
  nm := trim(coalesce(p_d->>'name','')); ct := trim(coalesce(p_d->>'contact','')); nt := left(trim(coalesce(p_d->>'note','')),40);
  rw := coalesce((p_d->>'ride_want')::boolean,false); pu := left(trim(coalesce(p_d->>'pickup','')),80);
  if rw and pu = '' then return jsonb_build_object('err','카풀이 필요하면 픽업 위치를 적어 주세요'); end if;
  if length(nm) not between 1 and 20 then return jsonb_build_object('err','이름을 1~20자로 적어 주세요'); end if;
  if length(ct) not between 2 and 40 then return jsonb_build_object('err','위챗 ID나 전화번호를 적어 주세요'); end if;
  if (select count(*) from guest_regs where match_id=m.id) >= 30 then return jsonb_build_object('err','신청 인원이 가득 찼습니다'); end if;
  select * into g from guest_regs where match_id=m.id and lower(contact)=lower(ct);
  if g.id is not null then old := g.ride_id;
   update guest_regs set name=nm, note=nt, ride_want=rw, pickup=pu, ride_id=case when rw then ride_id end where id=g.id returning * into g;
   if old is not null and g.ride_id is null then perform _ride_fill(old); end if;
  else insert into guest_regs(match_id,name,contact,note,ride_want,pickup) values(m.id,nm,ct,nt,rw,pu) returning * into g;
   perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '🙋 게스트 신청: '||nm,
    to_char(m.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' '||coalesce(m.title,'')||case when nt<>'' then ' · '||nt else '' end, '#/match/'||m.id);
  end if;
  if rw and g.ride_id is null then perform _notify(array(select driver_id from rides where match_id=m.id), '🚗 게스트 카풀 요청: '||nm, '픽업: '||pu||' · 자리가 있으면 태우기를 눌러 주세요', '#/match/'||m.id); end if;
  return jsonb_build_object('ok',true,'ck',g.cancel_key,'name',g.name);
 end if;
 if p_action = 'cancel' then
  delete from guest_regs where match_id=m.id and cancel_key::text = p_d->>'ck' returning * into g;
  if g.id is null then return jsonb_build_object('err','이미 취소되었습니다'); end if;
  if g.ride_id is not null then perform _ride_fill(g.ride_id);
   perform _notify(array(select driver_id from rides where id=g.ride_id), '게스트 카풀 취소: '||g.name, '게스트가 참가 신청을 취소했어요', '#/match/'||m.id); end if;
  perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '게스트 신청 취소: '||g.name, to_char(m.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' '||coalesce(m.title,''), '#/match/'||m.id);
  return jsonb_build_object('ok',true);
 end if;
 return jsonb_build_object('err','알 수 없는 요청');
end $$;
grant execute on function guest_pub(text,jsonb) to anon, authenticated;

-- 연말 시상: 카풀왕 집계에 게스트 탑승 포함
create or replace function awards(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members; staff boolean; m matches; y int; c awards_cfg; att boolean; res jsonb; ys timestamptz; ye timestamptz;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 staff := me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false);

 if p_action in ('mvpGet','mvpVote') then
  select * into m from matches where id=(p_d->>'id')::bigint;
  if m.id is null or coalesce(m.canceled,false) or now() < m.starts_at then return jsonb_build_object('none',true); end if;
  att := exists(select 1 from attends where match_id=m.id and member_id=me.id and status='참석');
  if p_action = 'mvpVote' then
   if now() > m.starts_at + interval '48 hours' then return _err('투표가 마감되었습니다'); end if;
   if not att then return _err('이 경기 참석자만 투표할 수 있습니다'); end if;
   if (p_d->>'target')::bigint = me.id then return _err('본인에게는 투표할 수 없습니다'); end if;
   if not exists(select 1 from attends where match_id=m.id and member_id=(p_d->>'target')::bigint and status='참석') then return _err('참석자 중에서 골라 주세요'); end if;
   insert into mvp_votes(match_id,voter_id,target_id) values(m.id, me.id, (p_d->>'target')::bigint)
    on conflict(match_id,voter_id) do update set target_id=excluded.target_id, at=now();
  end if;
  return jsonb_build_object('closes', m.starts_at + interval '48 hours', 'closed', now() > m.starts_at + interval '48 hours', 'can', att,
   'mine', (select target_id from mvp_votes where match_id=m.id and voter_id=me.id),
   'n', (select count(*) from mvp_votes where match_id=m.id),
   'cands', coalesce((select jsonb_agg(jsonb_build_object('id',a.member_id,'name',x.name) order by x.name) from attends a join members x on x.id=a.member_id
     where a.match_id=m.id and a.status='참석' and a.member_id <> me.id),'[]'::jsonb),
   'result', case when now() > m.starts_at + interval '48 hours' then coalesce((select jsonb_agg(jsonb_build_object('name',x.name,'v',t.v) order by t.v desc, x.name)
     from (select target_id, count(*) v from mvp_votes where match_id=m.id group by 1 order by 2 desc limit 3) t join members x on x.id=t.target_id),'[]'::jsonb) end);
 end if;

 y := coalesce(nullif(p_d->>'year','')::int, extract(year from now() at time zone 'Asia/Shanghai')::int);
 select * into c from awards_cfg where year=y;

 if p_action = 'state' then  -- 홈 배너용: 공개된 올해/작년 시상
  return jsonb_build_object('open', (select max(year) from awards_cfg where opened and opened_at > now() - interval '60 days'),
   'years', coalesce((select jsonb_agg(year) from awards_cfg where opened),'[]'::jsonb));
 end if;
 if p_action in ('open','close') then
  if not staff then return _err('운영진만 할 수 있습니다'); end if;
  insert into awards_cfg(year) values(y) on conflict do nothing;
  update awards_cfg set opened = (p_action='open'), opened_at = case when p_action='open' then now() end, opened_by = me.name where year=y;
  if p_action = 'open' then perform _notify(_ids(null), '🏆 '||y||' W.K.S.C 연말 시상 발표', '올해의 MVP·출석왕·카풀왕 등 수상자를 확인해 보세요', '#/awards/'||y); end if;
  return jsonb_build_object('ok',true);
 end if;
 if p_action = 'manual' then
  if not staff then return _err('운영진만 할 수 있습니다'); end if;
  if jsonb_typeof(p_d->'list') <> 'array' or jsonb_array_length(p_d->'list') > 6 then return _err('잘못된 입력'); end if;
  insert into awards_cfg(year, manual) values(y, p_d->'list') on conflict(year) do update set manual = excluded.manual;
  return jsonb_build_object('ok',true);
 end if;
 if p_action <> 'get' then return _err('알 수 없는 요청'); end if;
 if not coalesce(c.opened,false) and not staff then return jsonb_build_object('hidden',true); end if;

 ys := make_timestamptz(y,1,1,0,0,0,'Asia/Shanghai'); ye := make_timestamptz(y+1,1,1,0,0,0,'Asia/Shanghai');
 with mm as (select id, starts_at from matches where starts_at >= ys and starts_at < ye and starts_at < now() and not coalesce(canceled,false)),
 mem as (select id, name, joined_on from members where approved and left_at is null and not coalesce(dev,false)),
 st0 as (select x.id, x.name, x.joined_on,
   (select count(*) from mm where x.joined_on is null or mm.starts_at >= x.joined_on) total0,
   (select count(*) from attends a join mm on mm.id=a.match_id where a.member_id=x.id and a.status='참석') yes,
   (select coalesce(sum(jsonb_array_length(coalesce(a.guests,'[]'))),0) from attends a join mm on mm.id=a.match_id where a.member_id=x.id and a.status='참석') gst,
   (select count(*) from rides r join mm on mm.id=r.match_id where r.driver_id=x.id) drv,
   (select count(*) from ride_pax p join rides r on r.id=p.ride_id join mm on mm.id=r.match_id where r.driver_id=x.id)
    + (select count(*) from guest_regs g join rides r on r.id=g.ride_id join mm on mm.id=r.match_id where r.driver_id=x.id) pax
  from mem x),
 st as (select st0.*, greatest(total0, yes) total from st0),
 win as (select v.target_id id, count(*) wins from (select match_id, target_id, count(*) n, rank() over (partition by match_id order by count(*) desc) rk
   from mvp_votes v join mm on mm.id=v.match_id where mm.starts_at < now() - interval '48 hours' group by 1,2) v where rk=1 group by 1)
 select jsonb_build_object(
  'mvp', coalesce((select jsonb_agg(jsonb_build_object('name',st.name,'v',w.wins,'s','경기 MVP '||w.wins||'회') order by w.wins desc, st.yes desc) from (select * from win order by wins desc limit 3) w join st on st.id=w.id),'[]'),
  'attend', coalesce((select jsonb_agg(jsonb_build_object('name',name,'v',yes,'s',yes||'경기 · 출석률 '||round(yes*100.0/greatest(total,1))||'%') order by yes desc, yes*1.0/greatest(total,1) desc)
    from (select * from st where yes > 0 order by yes desc, yes*1.0/greatest(total,1) desc limit 3) t),'[]'),
  'carpool', coalesce((select jsonb_agg(jsonb_build_object('name',name,'v',drv,'s','운행 '||drv||'회 · '||pax||'명 태움') order by drv desc, pax desc)
    from (select * from st where drv > 0 order by drv desc, pax desc limit 3) t),'[]'),
  'rookie', coalesce((select jsonb_agg(jsonb_build_object('name',name,'v',yes,'s',to_char(joined_on,'FMMM')||'월 가입 · '||yes||'경기 출석') order by yes desc)
    from (select * from st where joined_on >= make_date(y,1,1) and joined_on < make_date(y+1,1,1) and yes > 0 order by yes desc limit 3) t),'[]'),
  'guest', coalesce((select jsonb_agg(jsonb_build_object('name',name,'v',gst,'s','게스트 '||gst||'명') order by gst desc)
    from (select * from st where gst > 0 order by gst desc limit 3) t),'[]'),
  'perfect', coalesce((select jsonb_agg(name order by name) from st where total >= 3 and yes >= total),'[]'),
  'matches', (select count(*) from mm)) into res;
 return res || jsonb_build_object('year', y, 'opened', coalesce(c.opened,false), 'opened_at', c.opened_at, 'opened_by', c.opened_by,
   'manual', coalesce(c.manual,'[]'::jsonb), 'staff', staff);
end $$;
grant execute on function awards(text,text,jsonb) to anon, authenticated;


-- ===== 회비 정상 운영 (12/15): 총무만 면제, 나머지 회원 모두 회비 대상, 12월부터 회비 관리 시작 =====
create or replace function _due(mid bigint, p_ym text) returns text language sql stable security definer set search_path=public as $$
 select case
 when coalesce((select dev from members where id=mid), false) then '해당없음'
 when exists(select 1 from dues d where d.member_id=mid and d.ym=left(p_ym,4) and d.status='연납') then '연납'
 when exists(select 1 from dues d where d.member_id=mid and d.ym=p_ym) then (select d.status from dues d where d.member_id=mid and d.ym=p_ym)
 when p_ym < coalesce((select nullif(v->>'start_ym','') from config where k='dues'), '9999-12') then '해당없음'
 when (select to_char(created_at at time zone 'Asia/Shanghai','YYYY-MM') from members where id=mid) > p_ym then '해당없음'
 when (select to_char(left_at,'YYYY-MM') from members where id=mid) <= p_ym then '해당없음'
 when exists(select 1 from dues_pause z where z.member_id=mid and coalesce(z.guest,false) and p_ym between z.from_ym and z.to_ym) then '해당없음'
 when coalesce((select dues_exempt or role = '총무' from members where id=mid), false) then '면제대상'  -- 총무는 회비 면제
 when exists(select 1 from dues_pause z where z.member_id=mid and p_ym between z.from_ym and z.to_ym) then '일시중단'
 else '미납' end $$;
update members set dues_exempt = false where dues_exempt;  -- 개별 면제 해제 (총무만 면제)
insert into config values('dues', '{"start_ym":"2026-12"}'::jsonb) on conflict(k) do update set v = config.v || jsonb_build_object('start_ym', coalesce(nullif(config.v->>'start_ym',''), '2026-12'));

-- ===== 결제안 간소화 (12/16): 신청자 본인 결재 단계는 자동 승인 =====
-- 회장이 올리면: 회장 자동 승인 → 부회장 결재 → 총무 지급 / 부회장이 올리면: 회장 결재 → (부회장 생략) → 총무 지급
create or replace function _pay_self() returns trigger language plpgsql security definer set search_path=public as $$
declare r text; nm text;
begin
 if new.type <> '지출' or new.status <> '회장결재' then return new; end if;
 select role, name into r, nm from members where id = new.applicant_id;
 if r = '부회장' then
  new.skip_vice := true;
 elsif r = '회장' then
  new.history := coalesce(new.history,'[]'::jsonb) || jsonb_build_array(jsonb_build_object('who',nm,'role','회장','act','승인','comment','본인 신청 · 자동 승인','at',now()));
  new.status := case when coalesce(new.skip_vice,false) then '지급대기' else '부회장결재' end;
 end if;
 return new;
end $$;
drop trigger if exists pay_self on pays;
create trigger pay_self before insert on pays for each row execute function _pay_self();

create or replace function _pay_self_noti() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.status = '부회장결재' then perform _notify(_ids(array['부회장']), '결제안 승인 요청', new.applicant||': '||new.title||' ¥'||new.amount, '#/pay/'||new.id);
 elsif new.status = '지급대기' then perform _notify(_ids(array['총무']), '송금 요청', new.title||' ¥'||new.amount, '#/pay/'||new.id); end if;
 return null;
end $$;
drop trigger if exists pay_self_noti on pays;
create trigger pay_self_noti after insert on pays for each row execute function _pay_self_noti();

-- 회장이 자동 승인된 건에 '결제안 승인 요청' 알림을 받지 않게 함
create or replace function _noti_skip() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.title = '결제안 승인 요청' and new.link ~ '^#/pay/\d+$'
  and exists(select 1 from members where id = new.to_id and role = '회장')
  and exists(select 1 from pays where id = substring(new.link from 7)::bigint and status <> '회장결재') then return null; end if;
 return new;
end $$;
drop trigger if exists noti_skip on notis;
create trigger noti_skip before insert on notis for each row execute function _noti_skip();

-- 이미 올라와 있는 본인 결재 건 정리
update pays p set skip_vice = true, status = '지급대기'
 from members m where m.id = p.applicant_id and m.role = '부회장' and p.status = '부회장결재';
update pays p set skip_vice = true
 from members m where m.id = p.applicant_id and m.role = '부회장' and p.status = '회장결재';
update pays p set status = case when p.skip_vice then '지급대기' else '부회장결재' end,
 history = p.history || jsonb_build_array(jsonb_build_object('who',m.name,'role','회장','act','승인','comment','본인 신청 · 자동 승인','at',now()))
 from members m where m.id = p.applicant_id and m.role = '회장' and p.status = '회장결재' and p.type = '지출';
select '설치 완료' as result;
