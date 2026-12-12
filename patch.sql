-- 패치: 아이폰(웹) 폰 알림 + 엑셀 장부(기존 양식) + 카풀(픽업) — 여러 번 실행해도 안전
set search_path=public, extensions;
-- ───── 아이폰(웹) 폰 알림: 홈 화면 앱의 웹 푸시 구독 · GitHub 자동 실행이 5분마다 보냄 ─────
create table if not exists push_subs(
 id bigint generated always as identity primary key, member_id bigint references members(id) on delete cascade,
 endpoint text unique not null, p256dh text not null, auth text not null, ua text default '',
 last_id bigint default 0, created_at timestamptz default now());
alter table push_subs enable row level security;

-- 회원용: 공개키 받기 · 구독 저장 · 해제
create or replace function webpush(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members;
begin
 if p_action = 'pub' then return jsonb_build_object('pub', (select v->>'pub' from config where k='vapid')); end if;
 select m.* into me from sessions s join members m on m.id = s.member_id
 where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if p_action = 'sub' then
 if coalesce(p_d->>'endpoint','') !~ '^https://[^[:space:]"<>]+$' or length(p_d->>'endpoint') not between 20 and 900 or coalesce(p_d->>'p256dh','') !~ '^[A-Za-z0-9_=-]{40,200}$' or coalesce(p_d->>'auth','') !~ '^[A-Za-z0-9_=-]{8,60}$'
 then return _err('알림 등록 정보가 올바르지 않습니다'); end if;
 delete from push_subs where member_id = me.id and endpoint <> p_d->>'endpoint' and ua = left(coalesce(p_d->>'ua',''),200);
 insert into push_subs(member_id, endpoint, p256dh, auth, ua, last_id)
 values(me.id, p_d->>'endpoint', p_d->>'p256dh', p_d->>'auth', left(coalesce(p_d->>'ua',''),200), coalesce((select max(id) from notis where to_id=me.id),0))
 on conflict(endpoint) do update set member_id=excluded.member_id, p256dh=excluded.p256dh, auth=excluded.auth;
 return jsonb_build_object('ok',true);
 elsif p_action = 'unsub' then
 delete from push_subs where member_id = me.id and endpoint = p_d->>'endpoint';
 return jsonb_build_object('ok',true);
 elsif p_action = 'has' then
 return jsonb_build_object('on', exists(select 1 from push_subs where member_id=me.id and endpoint = p_d->>'endpoint'));
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function webpush(text,text,jsonb) to anon, authenticated;

-- 보내는 쪽(GitHub 자동 실행, 동기화 키로 확인): 열쇠 저장 · 보낼 알림 가져오기 · 보낸 표시
create or replace function webpush_work(p_key text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare h text;
begin
 select v->>'hash' into h from config where k='sync_key';
 if h is null or length(coalesce(p_key,'')) < 24 or encode(digest(p_key,'sha256'),'hex') <> h then return jsonb_build_object('err','동기화 키가 맞지 않습니다'); end if;
 if p_action = 'keys' then
 if not exists(select 1 from config where k='vapid') and coalesce(p_d->>'pub','') ~ '^[A-Za-z0-9_-]{80,100}$' and coalesce(p_d->>'priv','') ~ '^[A-Za-z0-9_-]{40,50}$' then
 insert into config values('vapid', jsonb_build_object('pub', p_d->>'pub', 'priv', p_d->>'priv', 'at', now())); end if;
 return (select jsonb_build_object('pub', v->>'pub', 'priv', v->>'priv') from config where k='vapid');
 elsif p_action = 'pending' then
 return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth,
 'max', (select max(n.id) from notis n where n.to_id = s.member_id),
 'items', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'title', n.title, 'body', n.body, 'link', n.link) order by n.id)
 from (select * from notis n where n.to_id = s.member_id and n.id > s.last_id and n.created_at > now() - interval '1 day' order by n.id desc limit 5) n), '[]'::jsonb)))
 from push_subs s where exists(select 1 from notis n where n.to_id = s.member_id and n.id > s.last_id)), '[]'::jsonb);
 elsif p_action = 'done' then
 update push_subs s set last_id = greatest(s.last_id, (x->>'last')::bigint) from jsonb_array_elements(coalesce(p_d->'sent','[]')) x where s.id = (x->>'id')::bigint;
 delete from push_subs where id in (select (g#>>'{}')::bigint from jsonb_array_elements(coalesce(p_d->'gone','[]')) g);
 return jsonb_build_object('ok', true);
 end if;
 return jsonb_build_object('err','알 수 없는 요청');
end $$;
grant execute on function webpush_work(text,text,jsonb) to anon, authenticated;

-- 엑셀 장부(기존 양식) 내려받기용 데이터: 그 해 지급완료 내역 · 회비 기록 · 회원
create or replace function ledger(p_token text, p_year int) returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; s timestamptz; e timestamptz;
begin
 select m.* into me from sessions x join members m on m.id = x.member_id
 where x.token::text = p_token and m.approved and x.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if me.role = '게스트' then return _err('게스트는 이용할 수 없습니다'); end if;
 s := make_timestamptz(p_year,1,1,0,0,0,'Asia/Shanghai'); e := make_timestamptz(p_year+1,1,1,0,0,0,'Asia/Shanghai');
 return jsonb_build_object('year', p_year,
 'fee', coalesce((select (v->>'amount')::numeric from config where k='dues'),0),
 'carry', coalesce((select sum(case when type='수입' then amount else -amount end) from pays where status='지급완료' and paid_at < s),0),
 'pays', coalesce((select jsonb_agg(jsonb_build_object('type',type,'title',title,'category',category,'amount',amount,'reason',coalesce(reason,''),'who',coalesce(who,''),
 't', to_char(paid_at at time zone 'Asia/Shanghai','YYYY-MM-DD HH24:MI')) order by paid_at, id)
 from pays where status='지급완료' and paid_at >= s and paid_at < e),'[]'::jsonb),
 'members', coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'role',role,'back_no',back_no,'size',size,'birth',birth,'left_at',left_at,'joined_on',joined_on) order by id)
 from members where approved and not coalesce(dev,false) and (left_at is null or left_at >= make_date(p_year,1,1))),'[]'::jsonb),
 'dues', coalesce((select jsonb_agg(jsonb_build_object('mid',member_id,'ym',ym,'status',status,'amount',amount)) from dues where ym like p_year||'%'),'[]'::jsonb));
end $$;
grant execute on function ledger(text,int) to anon, authenticated;

-- ───── 카풀(픽업): 차량 등록·픽업 위치, 경기마다 운행·탑승 ─────
alter table members add column if not exists car jsonb;        -- {model, plate, seats, areas[]}
alter table members add column if not exists pickup text;      -- 기본 픽업 위치 (글자)
create table if not exists rides(
 id bigint generated always as identity primary key, match_id bigint references matches(id) on delete cascade,
 driver_id bigint references members(id) on delete cascade, depart text default '', seats int default 3,
 areas jsonb default '[]', created_at timestamptz default now(), unique(match_id, driver_id));
create table if not exists ride_pax(
 match_id bigint references matches(id) on delete cascade, member_id bigint references members(id) on delete cascade,
 ride_id bigint references rides(id) on delete set null, pickup text default '', at timestamptz default now(),
 primary key(match_id, member_id));
alter table rides enable row level security;
alter table ride_pax enable row level security;

create or replace function ride(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; mid bigint; rid bigint; r rides; n int; who bigint; t text;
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

 if p_action = 'list' then
 return jsonb_build_object(
 'rides', coalesce((select jsonb_agg(jsonb_build_object('id',rd.id,'driver_id',rd.driver_id,'driver',d.name,'photo',d.photo,'model',d.car->>'model','plate',d.car->>'plate',
 'depart',rd.depart,'seats',rd.seats,'areas',rd.areas,
 'pax', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at) from ride_pax x join members m on m.id=x.member_id where x.ride_id=rd.id),'[]'::jsonb)) order by rd.created_at)
 from rides rd join members d on d.id=rd.driver_id where rd.match_id=mid),'[]'::jsonb),
 'reqs', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at)
 from ride_pax x join members m on m.id=x.member_id where x.match_id=mid and x.ride_id is null),'[]'::jsonb),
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
 if (select count(*) from ride_pax x join rides rd on rd.id=x.ride_id where rd.match_id=mid and rd.driver_id=me.id) > n then return _err('이미 탄 사람이 더 많아요. 먼저 내리기를 해 주세요'); end if;
 return jsonb_build_object('ok',true);
 elsif p_action = 'close' then
 select * into r from rides where match_id=mid and driver_id=me.id;
 if r.id is null then return jsonb_build_object('ok',true); end if;
 perform _notify(array(select member_id from ride_pax where ride_id=r.id), '카풀 운행 취소', me.name||'님 차 운행이 취소되어 픽업 요청으로 바뀌었어요. 다른 차를 골라 주세요', '#/match/'||mid);
 update ride_pax set ride_id=null where ride_id=r.id; delete from rides where id=r.id;
 return jsonb_build_object('ok',true);
 elsif p_action = 'join' then
 -- ride_id 있으면 그 차에 탑승, 없으면 픽업 요청만
 rid := nullif(p_d->>'ride_id','')::bigint;
 if exists(select 1 from rides where match_id=mid and driver_id=me.id) then return _err('운전자는 다른 차에 탈 수 없어요 (먼저 운행 취소)'); end if;
 t := left(trim(coalesce(nullif(p_d->>'pickup',''), me.pickup, '')),120);
 if t = '' then return _err('픽업 위치를 적어 주세요'); end if;
 if rid is not null then
 select * into r from rides where id=rid and match_id=mid for update;
 if r.id is null then return _err('운행이 취소된 차입니다'); end if;
 if (select count(*) from ride_pax where ride_id=rid and member_id<>me.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
 end if;
 insert into ride_pax(match_id, member_id, ride_id, pickup) values(mid, me.id, rid, t)
 on conflict(match_id, member_id) do update set ride_id=excluded.ride_id, pickup=excluded.pickup, at=now();
 if rid is not null then perform _notify(array[r.driver_id], '카풀 탑승', me.name||'님이 탔어요 · 픽업: '||t, '#/match/'||mid);
 else perform _notify(array(select driver_id from rides where match_id=mid), '픽업 요청', me.name||'님이 픽업을 요청했어요 · '||t, '#/match/'||mid); end if;
 return jsonb_build_object('ok',true);
 elsif p_action = 'leave' then
 select rd.driver_id into who from ride_pax x join rides rd on rd.id=x.ride_id where x.match_id=mid and x.member_id=me.id;
 delete from ride_pax where match_id=mid and member_id=me.id;
 if who is not null then perform _notify(array[who], '카풀 하차', me.name||'님이 탑승을 취소했어요', '#/match/'||mid); end if;
 return jsonb_build_object('ok',true);
 elsif p_action in ('kick','pick') then
 -- 운전자: 탑승자 내리기(픽업 요청으로 되돌림) / 픽업 요청자 태우기
 select * into r from rides where match_id=mid and driver_id=me.id for update;
 if r.id is null then return _err('먼저 이번 경기 운행을 켜 주세요'); end if;
 who := (p_d->>'member_id')::bigint;
 if p_action = 'kick' then
 update ride_pax set ride_id=null where match_id=mid and member_id=who and ride_id=r.id;
 if found then perform _notify(array[who], '카풀 하차', me.name||'님 차에서 내려졌어요 (위치가 안 맞는 등). 다른 차를 골라 주세요', '#/match/'||mid); end if;
 else
 if (select count(*) from ride_pax where ride_id=r.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
 update ride_pax set ride_id=r.id where match_id=mid and member_id=who and ride_id is null;
 if not found then return _err('이미 다른 차에 탔어요'); end if;
 perform _notify(array[who], '카풀 확정', me.name||'님 차로 픽업해요'||case when r.depart<>'' then ' · '||r.depart||' 출발' else '' end, '#/match/'||mid);
 end if;
 return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function ride(text,text,jsonb) to anon, authenticated;

select '설치 완료' as result;
