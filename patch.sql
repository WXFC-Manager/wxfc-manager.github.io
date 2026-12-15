-- 패치: 카풀 선착순 대기 + 구장 사용권 잔여 + 평일 운동(회원 모집) + 신입 추천인 + 연말 시상·경기 MVP + 게스트 신청 링크 + 회비 화면 오류 수정 · 가입일 바로잡기 + 결산 발행 결재(감사·회장 승인) + 월말 결산 알림 + 탈퇴 예정자(미납 3개월) + 총무 업무 …
set search_path=public, extensions;
-- ───── 총무 업무: 용품 현황 · 구매처 · 업무 안내 · 신입 지급품 (가입 승인 시 총무에게 알림) ─────
alter table members add column if not exists kit_at timestamptz;
update members set kit_at = coalesce(kit_at, now()) where approved and kit_at is null;  -- 기존 회원은 지급 완료로 봄
insert into config values('ops', jsonb_build_object(
 'items', '[{"name":"키퍼 장갑","base":4,"have":3,"note":""},{"name":"축구공","base":6,"have":6,"note":"감독님이 필요하다고 하면 구매"},
 {"name":"전자 휘슬","base":3,"have":3,"note":""},{"name":"자동 공 바람주입기","base":1,"have":1,"note":""},{"name":"의료 구급상자","base":1,"have":1,"note":""},
 {"name":"형광 조끼","base":15,"have":15,"note":""},{"name":"빨강 조끼","base":4,"have":4,"note":""},{"name":"콘 드리블 세트","base":1,"have":0,"note":""},{"name":"작전판","base":1,"have":1,"note":""}]'::jsonb,
 'links', '[{"name":"신가드 스타킹","url":"https://e.tb.cn/h.73eqmlIvDuGY0j4?tk=iOimfExHEln"},{"name":"신가드","url":"https://e.tb.cn/h.73pa6V4doAF58dp?tk=pwiqfExv7Bw"},
 {"name":"자석말 (주문 제작)","url":"https://e.tb.cn/h.73yfEw4BKxIHwpQ?tk=Tj8yfExEtug"},{"name":"얼음주머니","url":"https://e.tb.cn/h.73yTrB70P1Nh9VG?tk=RM16fExCgtX"}]'::jsonb,
 'kit', '["유니폼","신가드","신가드 스타킹","양말 2켤레"]'::jsonb,
 'guide', E'## 월말 결산 (매달 말일)\n1. 앱 [결산]에서 그달 결산을 확인합니다.\n2. [결산 요약 복사]로 운영진방에 먼저 올립니다.\n3. 이상이 없으면 전체 공지로 올립니다.\n- 엑셀이 필요하면 [결산] → [연간] → [엑셀 장부 내려받기].\n## 신입 회원\n- 가입이 승인되면 총무에게 지급품 알림이 옵니다 (사이즈·등번호 포함).\n- 지급하고 이 화면에서 [지급 완료]를 누릅니다.\n## 축구공\n- 감독님이 필요하다고 하면 구매해서 드립니다.\n## 자석말 주문\n1. 구매처의 자석말 링크로 가게에 들어갑니다.\n2. 고객센터 채팅으로 회원 사진을 보냅니다.\n3. "3.5*3.5 方形", "老样子"(이전과 같은 모양), "2个"(개수)라고 말하면 만들어 줍니다.')
) on conflict(k) do nothing;

-- 가입 승인(또는 승인된 채 가입)되면: 신입 표시 + 총무(없으면 회장)에게 지급품 알림
create or replace function _newbie_kit() returns trigger
language plpgsql security definer set search_path=public, extensions as $$
declare kit text; to_ids bigint[];
begin
 if new.approved and not coalesce(new.dev,false) and new.left_at is null and new.kit_at is null
 and (tg_op = 'INSERT' or not coalesce(old.approved,false)) then
 select string_agg(x #>> '{}', ' · ') into kit from jsonb_array_elements(coalesce((select c.v->'kit' from config c where c.k='ops'),'[]')) x;
 to_ids := array(select id from members where approved and left_at is null and role = '총무' and id <> new.id);
 if cardinality(to_ids) = 0 then to_ids := array(select id from members where approved and left_at is null and role = '회장' and id <> new.id); end if;
 perform _notify(to_ids, '신입 회원 지급품 준비',
 new.name || '님 가입 · ' || coalesce(kit,'지급품') || ' (상의 ' || coalesce(nullif(new.size,''),'?') || ' / 하의 ' || coalesce(nullif(new.size_bot,''), nullif(new.size,''), '?')
 || case when coalesce(new.back_no,'') <> '' then ', 등번호 ' || new.back_no else '' end || ')', '#/ops');
 end if;
 return new;
end $$;
drop trigger if exists newbie_kit on members;
create trigger newbie_kit after insert or update of approved on members for each row execute function _newbie_kit();

-- 화면용: 보기(모든 회원) · 저장/지급 완료(회장·총무)
create or replace function ops(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; can boolean;
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
 where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 can := me.role in ('회장','총무') or coalesce(me.dev,false);
 if p_action = 'get' then
 return jsonb_build_object('cfg', (select v from config where k='ops'), 'can', can,
 'newbies', case when can or me.role in ('부회장','감독','코치') then coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'size',size,'size_bot',size_bot,'back_no',back_no,'joined_on',joined_on) order by id)
 from members where approved and left_at is null and kit_at is null and not coalesce(dev,false)),'[]'::jsonb) else '[]'::jsonb end);
 end if;
 if not can then return _err('회장·총무만 바꿀 수 있습니다'); end if;
 if p_action = 'save' then
 if jsonb_typeof(p_d->'items') <> 'array' or jsonb_typeof(p_d->'links') <> 'array' or jsonb_typeof(p_d->'kit') <> 'array' or length(p_d::text) > 20000 then return _err('잘못된 요청'); end if;
 if exists(select 1 from jsonb_array_elements(p_d->'links') l where coalesce(l->>'url','') <> '' and l->>'url' !~ '^https://[^[:space:]"<>]+$') then return _err('링크는 https:// 로 시작해야 합니다'); end if;
 insert into config values('ops', jsonb_build_object(
 'items', (select coalesce(jsonb_agg(jsonb_build_object('name',left(trim(i->>'name'),40),'base',greatest(0,coalesce(nullif(i->>'base','')::int,0)),'have',greatest(0,coalesce(nullif(i->>'have','')::int,0)),'note',left(coalesce(i->>'note',''),80))),'[]') from jsonb_array_elements(p_d->'items') i where trim(coalesce(i->>'name','')) <> ''),
 'links', (select coalesce(jsonb_agg(jsonb_build_object('name',left(trim(l->>'name'),40),'url',left(l->>'url',300))),'[]') from jsonb_array_elements(p_d->'links') l where trim(coalesce(l->>'name','')) <> ''),
 'kit', (select coalesce(jsonb_agg(left(trim(x#>>'{}'),30)),'[]') from jsonb_array_elements(p_d->'kit') x where trim(x#>>'{}') <> ''),
 'guide', left(coalesce(p_d->>'guide',''),6000), 'by', me.name, 'at', now()))
 on conflict(k) do update set v = excluded.v;
 return jsonb_build_object('ok',true);
 elsif p_action = 'kit' then
 update members set kit_at = case when (p_d->>'undo')::boolean then null else now() end where id = (p_d->>'member_id')::bigint;
 return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function ops(text,text,jsonb) to anon, authenticated;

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


-- ───── 회비 미납 3개월: 게스트 대신 '탈퇴 예정자' (참석 시 1회 참석비, 완납 시 자동 복귀) ─────
-- 하루 한 번(오전 9시 이후 첫 접속 때): 미납 알림(항상) · [자동 관리 켜짐일 때] 1주일 전 경고 · 3개월 미납 일반 회원은 '탈퇴 예정자'로 변경
-- 탈퇴 예정자: 직책·권한은 그대로, 경기 참석 시 1회 참석비(기본 50) · 미납 회비를 모두 내면 자동으로 해제
alter table members add column if not exists leaving_at date;
create or replace function _dues_daily() returns void language plpgsql security definer set search_path=public as $$
declare t date := (now() at time zone 'Asia/Shanghai')::date; cm text := to_char(t,'YYYY-MM'); d int := extract(day from t)::int;
 m members; u text[]; risk text[] := '{}'; lst text; off bigint[]; auto boolean; fee numeric;
begin
 if extract(hour from now() at time zone 'Asia/Shanghai') < 9 then return; end if;
 insert into config values('club', '{"guest_fee":50,"auto_demote":false}') on conflict do nothing;
 update config set v = v || jsonb_build_object('daily_on', t::text)
 where k='club' and coalesce(v->>'daily_on','') <> t::text returning coalesce((v->>'auto_demote')::boolean,false), coalesce((v->>'guest_fee')::numeric,50) into auto, fee;
 if not found then return; end if;
 off := _ids(array['회장','부회장','총무']);
 -- 매달 말일: 총무(없으면 회장)에게 월말 결산 안내
 if t = (date_trunc('month', t) + interval '1 month - 1 day')::date then
 perform _notify(coalesce(nullif(_ids(array['총무']), '{}'), _ids(array['회장'])), '📊 오늘은 월말 결산일',
 _mlab(cm)||' 결산을 확인해 운영진방에 먼저 올리고, 이상 없으면 전체 공지로 올려 주세요', '#/report/'||cm);
 end if;
 for m in select * from members where approved and left_at is null and role <> '게스트' and not coalesce(dev,false) order by id loop
 u := _unpaid(m.id);
 if cardinality(u) = 0 then
 if m.leaving_at is not null then
 update members set leaving_at = null where id = m.id;
 perform _notify(array[m.id], '회원 복귀', '미납 회비를 모두 내서 탈퇴 예정이 해제되었습니다', '#/me/dues');
 perform _notify(off, '탈퇴 예정 해제', m.name||' · 미납 회비 완납', '#/dues');
 end if;
 continue;
 end if;
 lst := (select string_agg(_mlab(x), ', ') from unnest(u) x);
 if auto and m.role = '회원' and cardinality(u) >= 3 and m.leaving_at is null then
 update members set leaving_at = t where id=m.id;
 insert into notices(title, body, by_name) values(m.name||' 회원 탈퇴 예정자 변경 안내',
 m.name||' 회원 회비 미납 3개월 경과로 탈퇴 예정자로 변경되었습니다.'||E'\n(미납: '||lst||')'||E'\n\n· 탈퇴 예정 기간에 경기에 참석하면 1회 '||trim(to_char(fee,'FM999990.##'))||'위안을 내야 합니다.'||E'\n· 미납 회비를 모두 내면 회원으로 돌아갑니다.', '자동');
 perform _notify(array[m.id], '탈퇴 예정자로 변경', '회비 미납 '||cardinality(u)||'개월('||lst||')로 탈퇴 예정자가 되었습니다. 경기 참석 시 1회 '||trim(to_char(fee,'FM999990.##'))||'위안 · 미납 회비를 내면 회원으로 돌아갑니다', '#/me/dues');
 perform _notify(off, '탈퇴 예정자 변경', m.name||' · 회비 미납 '||cardinality(u)||'개월('||lst||')', '#/dues');
 continue;
 end if;
 perform _notify(array[m.id], '회비 미납 안내', '미납 '||cardinality(u)||'개월 ('||lst||')'||
 case when m.leaving_at is not null then ' · 탈퇴 예정 중 (경기 참석 시 1회 '||trim(to_char(fee,'FM999990.##'))||'위안)'
 when m.role='회원' then ' · 3개월 미납 시 탈퇴 예정자로 변경됩니다' else '' end, '#/me/dues');
 if auto and m.role = '회원' and m.leaving_at is null and cardinality(u) = 2 and d <= 7 and _due(m.id, cm) = '미납' then
 insert into dues_alerts(member_id, ym, kind) values(m.id, cm, 'warn') on conflict do nothing;
 if found then
 perform _notify(array[m.id], '탈퇴 예정자 변경 예정 (1주일 전)', _mlab(cm)||' 회비를 '||_mlab(cm)||' 7일까지 내지 않으면 '||_mlab(cm)||' 8일에 탈퇴 예정자로 바뀝니다 (경기 참석 시 1회 '||trim(to_char(fee,'FM999990.##'))||'위안)', '#/me/dues');
 risk := risk || m.name;
 end if;
 end if;
 end loop;
 if cardinality(risk) > 0 then
 perform _notify(off, '탈퇴 예정 위험 회원', array_to_string(risk, ', ')||' · '||_mlab(cm)||' 7일까지 미납 시 탈퇴 예정자로 변경', '#/dues');
 end if;
exception when others then null;  -- 자동 처리에 문제가 생겨도 사이트 사용은 막지 않음
end $$;
revoke all on function _dues_daily() from public, anon, authenticated;
-- 탈퇴 예정자 명단 + 참석비 (경기 출책·조직 화면 표시용)
create or replace function leaving(p_token text) returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
begin
 if not exists(select 1 from sessions s join members m on m.id = s.member_id where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days')
 then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 return jsonb_build_object('fee', coalesce((select (v->>'guest_fee')::numeric from config where k='club'),50),
 'list', coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'since',leaving_at) order by leaving_at, name) from members where leaving_at is not null and left_at is null and approved),'[]'::jsonb));
end $$;
grant execute on function leaving(text) to anon, authenticated;
-- 결산 발행 결재: 총무(또는 회장)가 월말·연말 결산 발행을 요청 → 감사 확인 + 회장 승인 → 전체 공지로 자동 발행
-- 감사는 회장이 결산 화면에서 지정 (직책과 별개 · 1명). 감사가 없으면 회장 승인만으로 발행
alter table members add column if not exists auditor boolean default false;
create table if not exists settle_pubs(
 id bigint generated always as identity primary key,
 period text not null, title text, body text, status text default '대기',
 req_id bigint, req_name text, req_at timestamptz default now(),
 ok_audit text, ok_audit_at timestamptz, ok_boss text, ok_boss_at timestamptz,
 reason text, notice_id bigint, done_at timestamptz);
alter table settle_pubs enable row level security;
create index if not exists settle_pubs_period on settle_pubs(period, id desc);

create or replace function settle(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members; s settle_pubs; aud members; is_aud boolean; is_boss boolean; can_req boolean; nid bigint; lnk text;
begin
 select m.* into me from sessions x join members m on m.id = x.member_id
  where x.token::text = p_token and m.approved and x.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 select * into aud from members where auditor and approved and left_at is null order by id limit 1;
 is_aud := coalesce(me.auditor,false) and me.left_at is null;
 is_boss := me.role = '회장' or (coalesce(me.dev,false) and not exists(select 1 from members where role='회장' and approved and not coalesce(dev,false) and id <> me.id));
 can_req := me.role in ('회장','총무') or coalesce(me.dev,false);

 if p_action = 'mine' then  -- 홈: 내가 승인할 결산
  return jsonb_build_object('list', coalesce((select jsonb_agg(jsonb_build_object('id',id,'period',period,'title',title) order by id) from settle_pubs
   where status='대기' and ((is_aud and ok_audit is null) or (is_boss and ok_boss is null and (ok_audit is not null or aud.id is null)))),'[]'::jsonb));
 end if;

 if p_action = 'auditor' then  -- 회장이 감사 지정/해제
  if not is_boss then return _err('회장만 감사를 지정할 수 있습니다'); end if;
  update members set auditor = false where auditor and id is distinct from nullif(p_d->>'id','')::bigint;
  if nullif(p_d->>'id','') is not null then
   update members set auditor = true where id = (p_d->>'id')::bigint and approved and left_at is null;
   perform _notify(array[(p_d->>'id')::bigint], '감사로 지정되었어요', '월말·연말 결산은 감사 확인 후 발행돼요', '#/report');
  end if;
  return jsonb_build_object('ok',true);
 end if;

 if p_action = 'get' then
  select * into s from settle_pubs where period = p_d->>'period' order by id desc limit 1;
  return jsonb_build_object('pub', case when s.id is null then null else to_jsonb(s) end,
   'auditor', case when aud.id is null then null else jsonb_build_object('id',aud.id,'name',aud.name) end,
   'boss', (select name from members where role='회장' and approved and left_at is null order by id limit 1),
   'me', jsonb_build_object('aud',is_aud,'boss',is_boss,'req',can_req),
   'members', case when is_boss then coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'role',role) order by name) from members
     where approved and left_at is null and not coalesce(dev,false) and role <> '게스트'),'[]'::jsonb) end);
 end if;

 if p_action = 'request' then
  if not can_req then return _err('회장·총무만 발행을 요청할 수 있습니다'); end if;
  if coalesce(p_d->>'period','') !~ '^\d{4}(-\d{2})?$' or coalesce(trim(p_d->>'body'),'') = '' then return _err('결산 내용이 없습니다'); end if;
  update settle_pubs set status='취소', done_at=now() where period=p_d->>'period' and status='대기';
  insert into settle_pubs(period, title, body, req_id, req_name, ok_boss, ok_boss_at)
   values(p_d->>'period', left(trim(p_d->>'title'),100), left(p_d->>'body',5000), me.id, me.name,
    case when is_boss then me.name end, case when is_boss then now() end) returning * into s;
 elsif p_action in ('approve','reject','cancel') then
  select * into s from settle_pubs where id = (p_d->>'id')::bigint for update;
  if s.id is null or s.status <> '대기' then return _err('이미 처리된 요청입니다'); end if;
  if p_action = 'cancel' then
   if s.req_id <> me.id and not is_boss then return _err('요청한 사람이나 회장만 취소할 수 있습니다'); end if;
   update settle_pubs set status='취소', done_at=now() where id=s.id; return jsonb_build_object('ok',true);
  end if;
  if not ((is_aud and s.ok_audit is null) or (is_boss and s.ok_boss is null)) then return _err('지금은 승인할 차례가 아닙니다'); end if;
  if is_boss and not is_aud and s.ok_audit is null and aud.id is not null and p_action = 'approve' then return _err('감사 확인이 먼저 필요합니다'); end if;
  if p_action = 'reject' then
   update settle_pubs set status='반려', reason=left(coalesce(nullif(trim(p_d->>'reason'),''),'사유 없음'),300), done_at=now() where id=s.id;
   perform _notify(array[s.req_id], '결산 발행 반려', s.title||' · '||me.name||': '||left(coalesce(nullif(trim(p_d->>'reason'),''),'사유 없음'),100), '#/report/'||s.period);
   return jsonb_build_object('ok',true);
  end if;
  update settle_pubs set ok_audit = case when is_aud and ok_audit is null then me.name else ok_audit end,
   ok_audit_at = case when is_aud and ok_audit is null then now() else ok_audit_at end,
   ok_boss = case when is_boss and ok_boss is null and (ok_audit is not null or is_aud or aud.id is null) then me.name else ok_boss end,
   ok_boss_at = case when is_boss and ok_boss is null and (ok_audit is not null or is_aud or aud.id is null) then now() else ok_boss_at end
   where id=s.id returning * into s;
 else return _err('알 수 없는 요청');
 end if;

 lnk := '#/report/'||s.period;
 if s.ok_boss is not null and (s.ok_audit is not null or aud.id is null) then  -- 승인 완료 → 공지 발행
  insert into notices(title, body, by_name) values(s.title,
   s.body||E'\n\n✅ 확인: '||concat_ws(' · ', case when s.ok_audit is not null then '감사 '||s.ok_audit end, '회장 '||s.ok_boss), s.req_name) returning id into nid;
  update settle_pubs set status='발행', notice_id=nid, done_at=now() where id=s.id;
  perform _notify(_ids(null), '📊 '||s.title, '감사·회장 확인을 마친 결산이 공지로 올라왔어요', '#/notice/'||nid);
  if s.req_id <> me.id then perform _notify(array[s.req_id], '결산 발행 완료', s.title, '#/notice/'||nid); end if;
  return jsonb_build_object('ok',true,'published',true,'notice',nid);
 end if;
 if s.ok_audit is null and aud.id is not null then
  perform _notify(array[aud.id], '결산 확인 요청 (감사)', s.title||' · '||s.req_name||' 요청', lnk);
 else
  perform _notify(_ids(array['회장']), '결산 발행 승인 요청', s.title||case when s.ok_audit is not null then ' · 감사 확인 완료' else '' end, lnk);
 end if;
 return jsonb_build_object('ok',true);
end $$;
grant execute on function settle(text,text,jsonb) to anon, authenticated;
-- 가입일 바로잡기: 출범 때 한꺼번에 등록한 기존 회원은 '신입'이 아님 → 가입일 비움 (직접 넣은 가입일은 그대로)
update members set joined_on = null
 where joined_on = (created_at at time zone 'Asia/Shanghai')::date
 and (created_at in (select created_at from members group by created_at having count(*) >= 5) or created_at < '2026-12-12');
-- 게스트 신청 링크: 회원 누구나 경기 링크를 공유 → 게스트가 로그인 없이 이름·연락처로 신청(바로 확정) → 운영진 알림
alter table matches add column if not exists guest_key text;
create table if not exists guest_regs(
 id bigint generated always as identity primary key,
 match_id bigint references matches(id) on delete cascade, name text not null, contact text, note text,
 cancel_key uuid default gen_random_uuid(), created_at timestamptz default now());
alter table guest_regs enable row level security;
create index if not exists guest_regs_match on guest_regs(match_id);

-- 공개용(로그인 없음): 링크 키로만 접근
create or replace function guest_pub(p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare m matches; g guest_regs; k text := coalesce(p_d->>'key',''); mid bigint; nm text; ct text; nt text;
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
   'mine', coalesce((select jsonb_agg(jsonb_build_object('name',name,'ck',cancel_key)) from guest_regs where match_id=m.id
     and cancel_key::text in (select jsonb_array_elements_text(case when jsonb_typeof(p_d->'cks')='array' then p_d->'cks' else '[]' end))),'[]'::jsonb));
 end if;
 if p_action = 'join' then
  if coalesce(m.canceled,false) then return jsonb_build_object('err','취소된 경기입니다'); end if;
  if now() >= coalesce(m.deadline,m.starts_at) then return jsonb_build_object('err','신청이 마감되었습니다'); end if;
  nm := trim(coalesce(p_d->>'name','')); ct := trim(coalesce(p_d->>'contact','')); nt := left(trim(coalesce(p_d->>'note','')),40);
  if length(nm) not between 1 and 20 then return jsonb_build_object('err','이름을 1~20자로 적어 주세요'); end if;
  if length(ct) not between 2 and 40 then return jsonb_build_object('err','위챗 ID나 전화번호를 적어 주세요'); end if;
  if (select count(*) from guest_regs where match_id=m.id) >= 30 then return jsonb_build_object('err','신청 인원이 가득 찼습니다'); end if;
  select * into g from guest_regs where match_id=m.id and lower(contact)=lower(ct);
  if g.id is not null then update guest_regs set name=nm, note=nt where id=g.id returning * into g;
  else insert into guest_regs(match_id,name,contact,note) values(m.id,nm,ct,nt) returning * into g;
   perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '🙋 게스트 신청: '||nm,
    to_char(m.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' '||coalesce(m.title,'')||case when nt<>'' then ' · '||nt else '' end, '#/match/'||m.id);
  end if;
  return jsonb_build_object('ok',true,'ck',g.cancel_key,'name',g.name);
 end if;
 if p_action = 'cancel' then
  delete from guest_regs where match_id=m.id and cancel_key::text = p_d->>'ck' returning * into g;
  if g.id is null then return jsonb_build_object('err','이미 취소되었습니다'); end if;
  perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '게스트 신청 취소: '||g.name, to_char(m.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' '||coalesce(m.title,''), '#/match/'||m.id);
  return jsonb_build_object('ok',true);
 end if;
 return jsonb_build_object('err','알 수 없는 요청');
end $$;
grant execute on function guest_pub(text,jsonb) to anon, authenticated;

-- 회원용: 링크 만들기·명단(연락처는 운영진만)·삭제(운영진) + 시작하기 체크리스트 상태
create or replace function guests(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members; m matches; staff boolean;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 staff := me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false);
 if p_action = 'start' then
  return jsonb_build_object('app', exists(select 1 from sessions where member_id=me.id and kind='app' and created_at > now() - interval '180 days'),
   'push', exists(select 1 from push_subs where member_id=me.id));
 end if;
 select * into m from matches where id = (p_d->>'id')::bigint;
 if m.id is null then return jsonb_build_object('err','없는 경기입니다'); end if;
 if p_action = 'list' then
  return jsonb_build_object('list', coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'note',note,'at',created_at,
     'contact', case when staff then contact end) order by id) from guest_regs where match_id=m.id),'[]'::jsonb),
   'key', case when m.guest_key is not null then m.id||'-'||m.guest_key end);
 end if;
 if p_action = 'link' then
  if me.role = '게스트' then return jsonb_build_object('err','게스트는 이용할 수 없습니다'); end if;
  if m.guest_key is null then update matches set guest_key = encode(gen_random_bytes(9),'hex') where id=m.id returning * into m; end if;
  return jsonb_build_object('key', m.id||'-'||m.guest_key);
 end if;
 if p_action = 'del' then
  if not staff then return jsonb_build_object('err','운영진만 지울 수 있습니다'); end if;
  delete from guest_regs where id=(p_d->>'gid')::bigint and match_id=m.id; return jsonb_build_object('ok',true);
 end if;
 return jsonb_build_object('err','알 수 없는 요청');
end $$;
grant execute on function guests(text,text,jsonb) to anon, authenticated;
-- 연말 시상: 경기 MVP 투표(경기 시작 후 48시간, 참석자만, 본인 제외 1표) + 부문별 자동 집계 + 공로상(운영진 입력)
-- 운영진 누구나 '회원에게 공개' 전까지 회원에게는 숨김
create table if not exists mvp_votes(
 match_id bigint references matches(id) on delete cascade, voter_id bigint references members(id) on delete cascade,
 target_id bigint references members(id) on delete cascade, at timestamptz default now(), primary key(match_id, voter_id));
alter table mvp_votes enable row level security;
create table if not exists awards_cfg(year int primary key, opened boolean default false, opened_at timestamptz, opened_by text, manual jsonb default '[]');
alter table awards_cfg enable row level security;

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
   (select count(*) from ride_pax p join rides r on r.id=p.ride_id join mm on mm.id=r.match_id where r.driver_id=x.id) pax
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
-- 신입 추천인: 가입 신청 때 추천인(회원 실명) 입력 → 승인되면 추천인·총무에게 알림 → 총무 업무 화면에서 추천 보상 지급 체크
alter table members add column if not exists referrer_id bigint references members(id) on delete set null;
alter table members add column if not exists ref_paid_at timestamptz;
drop function if exists register(text,text,text,text,text,text,text);
create or replace function register(p_name text, p_pw text, p_photo text default null, p_birth text default null,
 p_back text default null, p_size text default null, p_size_bot text default null, p_ref text default null) returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare n int; m members; b date; rid bigint;
begin
 p_name := trim(coalesce(p_name,''));
 if nullif(p_birth,'') is not null then
  if p_birth !~ '^\d{4}-\d{2}-\d{2}$' then return _err('생년월일을 다시 확인하세요'); end if;
  b := p_birth::date;
  if b < date '1930-01-01' or b > current_date then return _err('생년월일을 다시 확인하세요'); end if;
 end if;
 if not _photo_ok(nullif(p_photo,'')) then p_photo := null; end if;
 if p_name = '' or length(coalesce(p_pw,'')) < 4 then return _err('이름과 비밀번호(4자 이상)를 입력하세요'); end if;
 if exists(select 1 from members where name = p_name) then return _err('이미 등록된 이름입니다'); end if;
 select count(*) into n from members;
 if nullif(p_back,'') is not null and p_back !~ '^\d{1,3}$' then return _err('등번호는 숫자 3자리까지'); end if;
 if nullif(p_size,'') is not null and not _size_ok(p_size) or nullif(p_size_bot,'') is not null and not _size_ok(p_size_bot) then return _err('사이즈를 다시 고르세요'); end if;
 if nullif(trim(p_ref),'') is not null then
  select id into rid from members where name = trim(p_ref) and approved and left_at is null and not coalesce(dev,false) and role <> '게스트';
  if rid is null then return _err('추천인 이름을 확인하세요 (회원 실명 그대로)'); end if;
 end if;
 insert into members(name,pw,role,approved,photo,birth,back_no,size,size_bot,referrer_id)
 values(p_name, crypt(p_pw, gen_salt('bf')), case when n=0 then '회장' else '회원' end, n=0, nullif(p_photo,''), b,
 nullif(p_back,''), nullif(p_size,''), coalesce(nullif(p_size_bot,''), nullif(p_size,'')), rid) returning * into m;
 if n > 0 then perform _notify(_ids(array['회장']), '가입 신청', m.name||'님이 가입을 신청했습니다'||coalesce(' (추천: '||(select name from members where id=rid)||')',''), '#/me/members'); end if;
 return jsonb_build_object('ok',true,'approved',m.approved);
end $$;
grant execute on function register(text,text,text,text,text,text,text,text) to anon, authenticated;

create or replace function _ref_notify() returns trigger
language plpgsql security definer set search_path=public, extensions as $$
declare r members; to_ids bigint[];
begin
 if new.approved and new.referrer_id is not null and (tg_op = 'INSERT' or not coalesce(old.approved,false)) then
  select * into r from members where id = new.referrer_id;
  if r.id is null then return new; end if;
  perform _notify(array[r.id], '🎉 추천한 신입이 가입했어요', new.name||'님이 가입 승인되었어요. 추천해 주셔서 고마워요!', '#/');
  to_ids := array(select id from members where approved and left_at is null and role = '총무' and id <> new.id);
  if cardinality(to_ids) = 0 then to_ids := array(select id from members where approved and left_at is null and role = '회장' and id <> new.id); end if;
  perform _notify(to_ids, '추천 보상 확인', r.name||'님 추천으로 '||new.name||'님 가입 · 보상 지급 후 [보상 완료]를 눌러 주세요', '#/ops');
 end if;
 return new;
end $$;
drop trigger if exists ref_notify on members;
create trigger ref_notify after insert or update of approved on members for each row execute function _ref_notify();

create or replace function refs(p_token text, p_action text, p_d jsonb default '{}')
returns jsonb language plpgsql security definer set search_path=public, extensions as $$
declare me members;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if not (me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false)) then return jsonb_build_object('list','[]'::jsonb); end if;
 if p_action = 'paid' then
  if not (me.role in ('회장','총무') or coalesce(me.dev,false)) then return _err('회장·총무만 체크할 수 있습니다'); end if;
  update members set ref_paid_at = case when coalesce((p_d->>'on')::boolean,true) then now() end where id=(p_d->>'id')::bigint and referrer_id is not null;
  return jsonb_build_object('ok',true);
 end if;
 return jsonb_build_object('list', coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'ref',r.name,'approved',m.approved,
   'joined', coalesce(m.joined_on, (m.created_at at time zone 'Asia/Shanghai')::date),'paid',m.ref_paid_at,'left',m.left_at is not null) order by m.id desc)
  from members m join members r on r.id=m.referrer_id),'[]'::jsonb), 'can', me.role in ('회장','총무') or coalesce(me.dev,false));
end $$;
grant execute on function refs(text,text,jsonb) to anon, authenticated;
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
alter table ride_pax add column if not exists wait_ride bigint references rides(id) on delete set null;
create or replace function _ride_fill(p_rid bigint) returns void
language plpgsql security definer set search_path=public as $$
declare r rides; x ride_pax; d text;
begin
 select * into r from rides where id=p_rid; if r.id is null then return; end if;
 d := (select name from members where id=r.driver_id);
 loop
  exit when (select count(*) from ride_pax where ride_id=r.id) >= r.seats;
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
 'wait', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at) from ride_pax x join members m on m.id=x.member_id where x.wait_ride=rd.id and x.ride_id is null),'[]'::jsonb)) order by rd.created_at)
 from rides rd join members d on d.id=rd.driver_id where rd.match_id=mid),'[]'::jsonb),
 'reqs', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at)
 from ride_pax x join members m on m.id=x.member_id where x.match_id=mid and x.ride_id is null and x.wait_ride is null),'[]'::jsonb),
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
 if old is distinct from rid and (select count(*) from ride_pax where ride_id=rid and member_id<>me.id) >= r.seats then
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
 elsif p_action in ('kick','pick') then
 -- 운전자: 탑승자 내리기(픽업 요청으로 되돌림) / 픽업 요청자 태우기
 select * into r from rides where match_id=mid and driver_id=me.id for update;
 if r.id is null then return _err('먼저 이번 경기 운행을 켜 주세요'); end if;
 who := (p_d->>'member_id')::bigint;
 if p_action = 'kick' then
 t := left(trim(coalesce(p_d->>'reason','')),80);
 if t = '' then return _err('내리는 사유를 적어 주세요'); end if;
 update ride_pax set ride_id=null, wait_ride=null where match_id=mid and member_id=who and ride_id=r.id;
 if found then perform _notify(array[who], '카풀 하차', me.name||'님 차에서 내려졌어요 · 사유: '||t||' · 다른 차를 골라 주세요', '#/match/'||mid); perform _ride_fill(r.id); end if;
 else
 if (select count(*) from ride_pax where ride_id=r.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
 update ride_pax set ride_id=r.id, at=now() where match_id=mid and member_id=who and ride_id is null and wait_ride is null;
 if not found then return _err('이미 다른 차에 탔어요'); end if;
 perform _notify(array[who], '카풀 확정', me.name||'님 차로 픽업해요'||case when r.depart<>'' then ' · '||r.depart||' 출발' else '' end, '#/match/'||mid);
 end if;
 return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function ride(text,text,jsonb) to anon, authenticated;
-- 抖音 쇼츠 링크 기능 제거 (예전 패치로 만들어졌다면 정리)
drop function if exists shorts(text,text,jsonb);
drop table if exists shorts;
select '설치 완료' as result;
