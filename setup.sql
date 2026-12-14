-- WXFC 축구회 시스템 설치 1/2 — Supabase SQL Editor에 붙여넣고 Run, 이어서 setup2.sql도 실행
create extension if not exists pgcrypto with schema extensions;

create table if not exists members(
 id bigint generated always as identity primary key,
 name text unique not null, pw text not null,
 role text not null default '회원', position text not null default '',
 approved boolean not null default false, created_at timestamptz default now());
create table if not exists sessions(
 token uuid primary key default gen_random_uuid(),
 member_id bigint references members(id) on delete cascade, created_at timestamptz default now());
create table if not exists pays(
 id bigint generated always as identity primary key,
 type text, title text, category text, amount numeric, reason text,
 receipts jsonb default '[]', proof jsonb default '[]', status text,
 applicant_id bigint, applicant text, reject_reason text default '',
 history jsonb default '[]', created_at timestamptz default now(), paid_at timestamptz);
create table if not exists meets(
 id bigint generated always as identity primary key,
 title text, mdate date, agenda text, files jsonb default '[]',
 minutes text default '', mfiles jsonb default '[]', status text, skip_vice boolean default false,
 by_id bigint, by_name text, history jsonb default '[]', created_at timestamptz default now());
create table if not exists notis(
 id bigint generated always as identity primary key,
 to_id bigint references members(id) on delete cascade,
 title text, body text, link text, read boolean default false, created_at timestamptz default now());
create table if not exists config(k text primary key, v jsonb);
-- 공지 (여러 개, 📌 고정, 게시 종료일)
create table if not exists notices(
 id bigint generated always as identity primary key,
 title text, body text default '', pinned boolean default false, until date,
 by_name text, created_at timestamptz default now(), updated_at timestamptz);
alter table notices enable row level security;
-- 예전 홈 공지(글 하나)를 첫 공지로 옮김 (한 번만)
insert into notices(title, body)
 select left(split_part(trim(v->>'text'), E'\n', 1), 40), trim(v->>'text') from config
 where k='notice' and coalesce(trim(v->>'text'),'') <> '' and not exists(select 1 from notices);
delete from config where k='notice';
-- 공지 종류: notice(일반) · signup(참가 신청) · election(임원 선거)
alter table notices add column if not exists kind text default 'notice';
alter table notices add column if not exists memo_label text;
alter table notices add column if not exists signup_until timestamptz;
alter table notices add column if not exists closed boolean default false;
alter table notices add column if not exists election_id bigint;
-- 참가 신청 (接龙). member_id 없음 = 운영진 대리 등록
create table if not exists signups(
 id bigint generated always as identity primary key,
 notice_id bigint references notices(id) on delete cascade,
 member_id bigint references members(id) on delete set null,
 name text not null, memo text default '', by_name text, created_at timestamptz default now());
create unique index if not exists signups_one on signups(notice_id, member_id) where member_id is not null;
-- 사이즈 조사: 공지(kind=signup, survey=size)에 응답하면 상의·하의·등번호가 함께 저장됨
alter table notices add column if not exists survey text;
alter table signups add column if not exists size text;
alter table signups add column if not exists size_bot text;
alter table signups add column if not exists back_no text;
alter table signups enable row level security;
-- 임원 선거: 추천(rec) → 후보 확정 → 익명 투표(vote) → 결과 (동점이면 재투표, round 증가)
create table if not exists elections(
 id bigint generated always as identity primary key,
 title text, positions text[] default array['회장','부회장','감독'],
 rec_until timestamptz, vote_until timestamptz, phase text default 'rec', round int default 0,
 apply_on date, applied boolean default false, created_at timestamptz default now());
create table if not exists nominations(
 id bigint generated always as identity primary key,
 election_id bigint references elections(id) on delete cascade,
 member_id bigint references members(id) on delete cascade,
 position text, candidate_id bigint references members(id) on delete cascade,
 reason text default '', named boolean default false, created_at timestamptz default now(),
 unique(election_id, member_id, position));
create table if not exists candidates(
 election_id bigint references elections(id) on delete cascade, round int, position text,
 candidate_id bigint references members(id) on delete cascade,
 primary key(election_id, round, position, candidate_id));
-- 익명 투표: 표는 개인 기록 없이 '집계 숫자'만 올림 (누가 무엇을 골랐는지 저장하지 않음)
create table if not exists tallies(
 election_id bigint references elections(id) on delete cascade, round int, position text, choice text, n int default 0,
 primary key(election_id, round, position, choice));
-- 투표 여부만 기록 (중복 투표 방지). 무엇을 골랐는지는 없음
create table if not exists voted(
 election_id bigint references elections(id) on delete cascade, round int,
 member_id bigint references members(id) on delete cascade,
 primary key(election_id, round, member_id));
alter table elections enable row level security;
alter table nominations enable row level security;
alter table candidates enable row level security;
alter table tallies enable row level security;
alter table voted enable row level security;
create table if not exists reqs(
 id bigint generated always as identity primary key,
 by_id bigint, by_name text, title text, body text, status text default '접수',
 reply text default '', replied_by text default '', created_at timestamptz default now(), updated_at timestamptz);
alter table pays add column if not exists skip_vice boolean default false;
create table if not exists polls(
 id bigint generated always as identity primary key,
 meet_id bigint references meets(id) on delete cascade, title text, options jsonb,
 closed boolean default false, deadline timestamptz, by_id bigint, by_name text, created_at timestamptz default now());
alter table members add column if not exists fail_count int default 0;
alter table members add column if not exists lock_until timestamptz;
alter table members add column if not exists dues_exempt boolean default false;
alter table members add column if not exists dues_note text default '';
alter table members add column if not exists video_admin boolean default false;
alter table members add column if not exists photo text;  -- 프로필 사진 주소 (없으면 축구회 로고)  -- 영상 관리 권한 (회장이 지정)
alter table members add column if not exists birth date;  -- 생년월일 (선택 입력, 본인·회장·root만 봄)
alter table members add column if not exists left_at date;   -- 탈퇴일: 기록은 남기고 명단·알림·로그인에서 제외
alter table members add column if not exists back_no text;   -- 등번호
alter table members add column if not exists size text;      -- 유니폼 상의 사이즈
alter table members add column if not exists size_bot text;  -- 유니폼 하의 사이즈
alter table members add column if not exists pw_reset boolean default false;  -- 초기 비밀번호: 첫 로그인 때 변경 안내
alter table members add column if not exists dev boolean default false;  -- 최고 관리자(root, 유지보수용): 회원 명단·회비·알림에서 빠지고 관리 권한만 가짐. Supabase SQL에서 set_root('비밀번호')로만 만들기
create table if not exists dues_pause(
 id bigint generated always as identity primary key, member_id bigint references members(id) on delete cascade,
 from_ym text, to_ym text, reason text default '', by_name text, created_at timestamptz default now());
create table if not exists dues(
 member_id bigint references members(id) on delete cascade, ym text, status text, amount numeric,
 paid_at timestamptz, by_name text, pay_id bigint, primary key(member_id, ym));
create table if not exists matches(
 id bigint generated always as identity primary key,
 title text, opponent text default '', starts_at timestamptz, venue text default '', address text default '', map_url text default '',
 format text default '11인제', need int default 11, memo text default '', deadline timestamptz,
 by_id bigint, by_name text, created_at timestamptz default now());
create table if not exists attends(
 match_id bigint references matches(id) on delete cascade, member_id bigint references members(id) on delete cascade,
 member_name text, status text, at timestamptz default now(), primary key(match_id, member_id));
-- 연말결산용: 수입의 보낸 사람(찬조자·회비 낸 회원), 회원 가입일
alter table pays add column if not exists who text;
alter table members add column if not exists joined_on date;
alter table members alter column joined_on set default current_date;
-- 상대팀: 이름만 저장 (경기의 opponent 글자와 이름으로 연결) · 감독·코치·회장의 공략 메모 · 회원 의견(GOOD/BAD)
create table if not exists opponents(
 id bigint generated always as identity primary key, name text unique not null,
 memo text default '', memo_by text, memo_at timestamptz, created_at timestamptz default now());
create table if not exists opp_notes(
 id bigint generated always as identity primary key, opp_id bigint references opponents(id) on delete cascade,
 match_id bigint references matches(id) on delete set null, member_id bigint references members(id) on delete cascade,
 kind text default 'BAD', body text, created_at timestamptz default now());
-- 구장: 한 번 쓴 구장 이름·주소를 기억 (경기를 지워도 남음)
create table if not exists venues(
 id bigint generated always as identity primary key, name text unique not null, address text default '', updated_at timestamptz default now());
alter table venues enable row level security;
insert into venues(name, address) select distinct on (trim(venue)) trim(venue), coalesce(address,'') from matches
 where trim(coalesce(venue,'')) <> '' order by trim(venue), id desc on conflict(name) do nothing;
alter table opponents enable row level security;
alter table opp_notes enable row level security;
update opp_notes set kind = case kind when '잘한 점' then 'GOOD' else 'BAD' end where kind not in ('GOOD','BAD');
alter table opp_notes alter column kind set default 'BAD';
insert into opponents(name) select distinct trim(opponent) from matches where trim(coalesce(opponent,'')) <> '' on conflict(name) do nothing;
-- 출책: 회원이 데려오는 게스트(이 경기에만), 경기 취소·일정 변경 안내, 출책 알림 설정과 보낸 기록
alter table attends add column if not exists guests jsonb default '[]';
alter table matches add column if not exists canceled boolean default false;
alter table matches add column if not exists lat double precision;  -- 구장 위치 (가오더 기준 GCJ-02 좌표)
alter table matches add column if not exists lng double precision;
alter table matches add column if not exists change_note text;
alter table matches add column if not exists changed_at timestamptz;
alter table matches add column if not exists rsvp_notify jsonb default '{"reg":true,"pre":true,"sum":true,"am":true}';
alter table matches add column if not exists rsvp_sent jsonb default '{}';
create table if not exists videos(
 id bigint generated always as identity primary key,
 doc_code text unique not null, sign text, link text, shot_at timestamptz, duration text default '', title text default '',
 match_id bigint references matches(id) on delete set null, hidden boolean default false, created_at timestamptz default now());
alter table videos add column if not exists mp4 text;
alter table videos add column if not exists mp4_until timestamptz;
alter table videos add column if not exists link_manual boolean default false;  -- 영상 관리자가 직접 연결/해제한 영상은 자동 연결 안 함
alter table videos add column if not exists missing int default 0;      -- XbotGo 목록에 연속으로 안 보인 횟수
alter table videos add column if not exists gone boolean default false;  -- 2번 연속 안 보이면 XbotGo에서 지운 것으로 보고 자동 숨김 (다시 보이면 복구)
create table if not exists votes(
 poll_id bigint references polls(id) on delete cascade, member_id bigint references members(id) on delete cascade,
 member_name text, choice int, at timestamptz default now(), primary key(poll_id, member_id));
update pays set status='회장결재' where status='승인대기';
update pays set status='지급대기' where status='승인';

-- 테이블 직접 접근 금지 (모든 처리는 아래 함수로만)
alter table members enable row level security;
alter table sessions enable row level security;
alter table pays enable row level security;
alter table meets enable row level security;
alter table notis enable row level security;
alter table config enable row level security;
alter table reqs enable row level security;
alter table polls enable row level security;
alter table votes enable row level security;
alter table videos enable row level security;
alter table dues enable row level security;
alter table dues_pause enable row level security;
alter table matches enable row level security;
alter table attends enable row level security;

create or replace function _hist(m members, a text, c text) returns jsonb language sql stable as $$
 select jsonb_build_array(jsonb_build_object('who',m.name,'role',m.role,'act',a,'comment',coalesce(c,''),'at',now())) $$;
create or replace function _ids(roles text[]) returns bigint[] language sql stable security definer set search_path=public as $$
 select coalesce(array_agg(id),'{}') from members where approved and not coalesce(dev,false) and left_at is null and (roles is null or role = any(roles)) $$;
create or replace function _notify(ids bigint[], t text, b text, l text) returns void language sql security definer set search_path=public as $$
 insert into notis(to_id,title,body,link) select distinct x,t,b,l from unnest(ids) x where x is not null $$;
create or replace function _err(m text) returns jsonb language sql immutable as $$ select jsonb_build_object('err',m) $$;

-- 회비 미납 자동 관리 (회칙 제5조: 매월 첫째 주 납부 · 3회 이상 미납 시 권리 박탈)
alter table dues_pause add column if not exists guest boolean default false;  -- 게스트 기간 (회비 안 쌓임)
create table if not exists dues_alerts(member_id bigint references members(id) on delete cascade, ym text, kind text,
 at timestamptz default now(), primary key(member_id, ym, kind));
alter table dues_alerts enable row level security;
insert into config values('club', '{"guest_fee":50,"auto_demote":false}') on conflict do nothing;
-- 회원의 그 달 회비 상태: 가입 전 달은 해당없음, 연납 > 그 달 기록(납부·면제) > 면제 대상 > 일시중단 > 미납
create or replace function _due(mid bigint, p_ym text) returns text language sql stable security definer set search_path=public as $$
 select case
 when coalesce((select dev from members where id=mid), false) then '해당없음'  -- 최고 관리자(root) 계정은 회비 대상 아님
 when exists(select 1 from dues d where d.member_id=mid and d.ym=left(p_ym,4) and d.status='연납') then '연납'
 when exists(select 1 from dues d where d.member_id=mid and d.ym=p_ym) then (select d.status from dues d where d.member_id=mid and d.ym=p_ym)
 -- 회비 관리가 '중지'면 미납으로 보지 않음. '시작'을 누른 달부터 미납 계산 (start_ym 없으면 중지 상태)
 when p_ym < coalesce((select nullif(v->>'start_ym','') from config where k='dues'), '9999-12') then '해당없음'
 -- 기록이 없는 달: 가입 전이면 해당없음 (이관한 지난 장부는 위에서 먼저 보임)
 when (select to_char(created_at at time zone 'Asia/Shanghai','YYYY-MM') from members where id=mid) > p_ym then '해당없음'
 when (select to_char(left_at,'YYYY-MM') from members where id=mid) <= p_ym then '해당없음'  -- 탈퇴한 달부터
 when exists(select 1 from dues_pause z where z.member_id=mid and coalesce(z.guest,false) and p_ym between z.from_ym and z.to_ym) then '해당없음'
 when coalesce((select dues_exempt from members where id=mid), false) then '면제대상'
 when exists(select 1 from dues_pause z where z.member_id=mid and p_ym between z.from_ym and z.to_ym) then '일시중단'
 else '미납' end $$;

-- 미납 달 목록: 가입 다음 달부터, 매달 8일이 지나면(첫째 주 납부 원칙) 그 달도 계산
create or replace function _unpaid(mid bigint) returns text[] language sql stable security definer set search_path=public as $$
 select coalesce(array_agg(ym order by ym), '{}') from (
 select to_char(g,'YYYY-MM') ym from members m, generate_series(
 date_trunc('month', m.created_at at time zone 'Asia/Shanghai') + interval '1 month',
 date_trunc('month', (now() at time zone 'Asia/Shanghai') - interval '7 days'), interval '1 month') g
 where m.id=mid) t where _due(mid, ym) = '미납' $$;
revoke all on function _unpaid(bigint) from public, anon, authenticated;

create or replace function _mlab(ym text) returns text language sql immutable as $$ select split_part(ym,'-',2)::int||'월' $$;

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

-- 강등 위험·대상 목록 (일반 회원, 미납 2개월 이상)
create or replace function _dues_risk() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'months',to_jsonb(u)) order by cardinality(u) desc, name),'[]'::jsonb)
 from (select id, name, _unpaid(id) u from members where approved and role='회원') t where cardinality(u) >= 2 $$;
revoke all on function _dues_risk() from public, anon, authenticated;

-- 최고 관리자(root) 계정 만들기·비밀번호 바꾸기: Supabase SQL Editor에서만 실행 →  select set_root('원하는 비밀번호');
-- (비밀번호를 공개 저장소에 적지 않기 위해 직접 입력)
create or replace function set_root(p_pw text) returns text language plpgsql security definer set search_path=public, extensions as $$
begin
 if length(coalesce(p_pw,'')) < 4 then return '비밀번호는 4자 이상'; end if;
 update members set dev=false where dev and name <> 'root';
 insert into members(name, pw, role, approved, dev) values('root', crypt(p_pw, gen_salt('bf')), '회원', true, true)
 on conflict (name) do update set pw=excluded.pw, approved=true, dev=true, role='회원', fail_count=0, lock_until=null;
 delete from sessions where member_id=(select id from members where name='root');
 return '최고 관리자 계정 준비 완료: 아이디 root';
end $$;
revoke all on function set_root(text) from public, anon, authenticated;

-- 출책 알림 (10분마다): 마감 하루 전·3시간 전 미응답자 · 마감 후 운영진 요약 · 경기 당일 아침 참석자 안내
create or replace function _rsvp_tick() returns void language plpgsql security definer set search_path=public as $$
declare x matches; dl timestamptz; nf jsonb; sent jsonb; ids bigint[]; y int; g int; nn int; mm int; tl text;
begin
 for x in select * from matches where not coalesce(canceled,false) and starts_at > now() - interval '1 hour' and starts_at < now() + interval '15 days' loop
 dl := coalesce(x.deadline, x.starts_at); nf := coalesce(x.rsvp_notify, '{}'); sent := coalesce(x.rsvp_sent, '{}');
 tl := x.title || coalesce(nullif(' vs ' || x.opponent, ' vs '), '') || ' · ' || to_char(x.starts_at at time zone 'Asia/Shanghai', 'MM/DD HH24:MI');
 select coalesce(array_agg(m.id),'{}') into ids from members m where m.approved and m.left_at is null and not coalesce(m.dev,false)
 and not exists(select 1 from attends a where a.match_id=x.id and a.member_id=m.id);
 if coalesce((nf->>'pre')::boolean,true) and now() < dl then
 if not sent ? 'd1' and now() >= dl - interval '24 hours' and x.created_at < dl - interval '24 hours' then
 perform _notify(ids, '출책 마감까지 하루 남았어요', tl || ' · 마감 ' || to_char(dl at time zone 'Asia/Shanghai', 'MM/DD HH24:MI'), '#/match/'||x.id);
 sent := sent || '{"d1":true}';
 end if;
 if not sent ? 'h3' and now() >= dl - interval '3 hours' and x.created_at < dl - interval '3 hours' then
 perform _notify(ids, '출책 마감 3시간 전이에요', tl, '#/match/'||x.id); sent := sent || '{"h3":true}';
 end if;
 end if;
 if coalesce((nf->>'sum')::boolean,true) and not sent ? 'sum' and now() >= dl then
 select count(*) filter (where status='참석'), coalesce(sum(jsonb_array_length(coalesce(guests,'[]'))) filter (where status='참석'),0),
 count(*) filter (where status='불참'), count(*) filter (where status='미정') into y, g, nn, mm from attends where match_id=x.id;
 perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '출책 마감 요약',
 tl || ' · 참석 ' || y || ' · 게스트 ' || g || ' · 불참 ' || nn || ' · 미정 ' || mm || ' · 미응답 ' || cardinality(ids), '#/match/'||x.id);
 sent := sent || '{"sum":true}';
 end if;
 if coalesce((nf->>'am')::boolean,true) and not sent ? 'am' and now() < x.starts_at
 and (now() at time zone 'Asia/Shanghai')::date = (x.starts_at at time zone 'Asia/Shanghai')::date and extract(hour from now() at time zone 'Asia/Shanghai') >= 7 then
 perform _notify(array(select member_id from attends where match_id=x.id and status='참석'), '오늘 경기예요',
 to_char(x.starts_at at time zone 'Asia/Shanghai', 'HH24:MI') || ' · ' || coalesce(nullif(x.venue,''), '구장 미정') || ' · ' || x.title, '#/match/'||x.id);
 sent := sent || '{"am":true}';
 end if;
 if sent is distinct from coalesce(x.rsvp_sent, '{}') then update matches set rsvp_sent = sent where id = x.id; end if;
 end loop;
exception when others then null;  -- 알림에 문제가 생겨도 사이트 사용은 막지 않음
end $$;
revoke all on function _rsvp_tick() from public, anon, authenticated;
do $cron2$ begin
 create extension if not exists pg_cron with schema pg_catalog;
 perform cron.schedule('wxfc-rsvp', '*/10 * * * *', 'select public._rsvp_tick()');
exception when others then raise notice '출책 알림 예약 실패 (앱 접속 때 처리로 대신함): %', sqlerrm;
end $cron2$;

-- 매일 09:05(중국 시간) 자동 실행 — 아무도 앱을 안 열어도 미납 알림·자동 강등이 정해진 시간에 처리됨 (Supabase pg_cron)
do $cron$ begin
 create extension if not exists pg_cron with schema pg_catalog;
 perform cron.schedule('wxfc-dues-daily', '5 1 * * *', 'select public._dues_daily()');
exception when others then raise notice '자동 실행 예약 실패 (앱 접속 때 처리로 대신함): %', sqlerrm;
end $cron$;


-- XbotGo 자동 연동: GitHub 자동 작업이 '동기화 키'로만 호출 (키 원문은 GitHub 금고에만, 여기엔 해시만 저장)
-- 경기 영상 자동 연결: 경기 시작 ~ 경기 종료 후 1일 안에 찍힌 영상 → 그 경기 (경기 전 영상은 연결 안 함)
-- (경기 종료 시각은 따로 없어서 '시작 + 3시간'으로 봄. 여러 경기에 걸리면 영상 직전에 시작한 경기)
create or replace function _vlink() returns void language sql security definer set search_path=public as $$
 update videos v set match_id = (select m.id from matches m
 where v.shot_at between m.starts_at and m.starts_at + interval '3 hours' + interval '1 day'
 order by m.starts_at desc limit 1)
 where v.match_id is null and not coalesce(v.link_manual, false) and v.shot_at is not null;
$$;
revoke all on function _vlink() from public, anon, authenticated;

create or replace function video_sync(p_key text, p_items jsonb default '[]', p_status jsonb default null) returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare h text; it jsonb; n int := 0; vid bigint; seen jsonb; n_gone int := 0;
begin
 select v->>'hash' into h from config where k='sync_key';
 if h is null or length(coalesce(p_key,'')) < 24 or encode(digest(p_key,'sha256'),'hex') <> h then
 return jsonb_build_object('err','동기화 키가 맞지 않습니다'); end if;
 if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 500 then return jsonb_build_object('err','잘못된 요청'); end if;
 for it in select * from jsonb_array_elements(p_items) loop
 if coalesce(it->>'doc_code','') !~ '^[A-Za-z0-9_-]{8,64}$' then continue; end if;
 if coalesce(it->>'link','') <> '' and (it->>'link' !~ '^https://[^[:space:]"<>]+$' or length(it->>'link') > 600) then continue; end if;
 if coalesce(it->>'mp4','') <> '' and (it->>'mp4' !~ '^https://[^[:space:]"<>]+$' or length(it->>'mp4') > 1200) then continue; end if;
 insert into videos(doc_code, sign, link, shot_at, duration, title, mp4, mp4_until)
 values(it->>'doc_code', left(it->>'sign',300), it->>'link', nullif(it->>'shot_at','')::timestamptz, left(coalesce(it->>'duration',''),20), left(coalesce(it->>'title',''),80),
 nullif(it->>'mp4',''), nullif(it->>'mp4_until','')::timestamptz)
 on conflict(doc_code) do update set sign = coalesce(excluded.sign, videos.sign), link = coalesce(excluded.link, videos.link),
 mp4 = coalesce(excluded.mp4, videos.mp4), mp4_until = coalesce(excluded.mp4_until, videos.mp4_until),
 shot_at = coalesce(excluded.shot_at, videos.shot_at), duration = coalesce(nullif(excluded.duration,''), videos.duration)
 returning id into vid;
 n := n + 1;
 end loop;
 -- XbotGo에서 지운 영상 정리: 전체 목록을 끝까지 받았을 때만, 2번 연속 안 보이면 숨김 (일시 오류로 잘못 숨기는 것 방지)
 seen := p_status->'seen';
 if p_status is not null then p_status := p_status - 'seen'; end if;
 if jsonb_typeof(seen) = 'array' and jsonb_array_length(seen) > 0 and coalesce((p_status->>'complete')::boolean, false) then
 update videos set missing = 0, hidden = case when gone then false else hidden end, gone = false where doc_code in (select jsonb_array_elements_text(seen)) and (missing <> 0 or gone);
 update videos set missing = missing + 1 where doc_code not in (select jsonb_array_elements_text(seen));
 update videos set gone = true, hidden = true where missing >= 2 and not gone and not hidden;
 get diagnostics n_gone = row_count;
 p_status := p_status || jsonb_build_object('removed', n_gone);
 end if;
 perform _vlink();
 if p_status is not null then
 insert into config values('video_sync_status', p_status || jsonb_build_object('at', now(), 'saved', n))
 on conflict(k) do update set v=excluded.v;
 delete from config where k='sync_request';   -- 가져오기를 마쳤으니 수동 요청 처리 완료
 end if;
 return jsonb_build_object('ok', true, 'saved', n, 'removed', n_gone, 'requested', (select v->>'at' from config where k='sync_request'),
 'known', coalesce((select jsonb_agg(doc_code) from videos where sign is not null), '[]'::jsonb));
end $$;

create or replace function ping() returns text language sql as $$ select 'ok' $$;

drop function if exists register(text,text);
-- 유니폼 사이즈 목록
create or replace function _size_ok(z text) returns boolean language sql immutable as $$ select z in ('S','M','L','XL','2XL','3XL','4XL') $$;
-- 가입 화면: 등번호가 이미 쓰이는지만 알려 줌 (이름은 알려 주지 않음)
create or replace function back_taken(p_no text) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from members where back_no = nullif(trim(p_no),'') and approved and left_at is null and not coalesce(dev,false)) $$;
revoke all on function back_taken(text) from public;
grant execute on function back_taken(text) to anon, authenticated;

drop function if exists register(text,text,text);
drop function if exists register(text,text,text,text);
create or replace function register(p_name text, p_pw text, p_photo text default null, p_birth text default null,
 p_back text default null, p_size text default null, p_size_bot text default null) returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare n int; m members; b date;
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
 insert into members(name,pw,role,approved,photo,birth,back_no,size,size_bot)
 values(p_name, crypt(p_pw, gen_salt('bf')), case when n=0 then '회장' else '회원' end, n=0, nullif(p_photo,''), b,
 nullif(p_back,''), nullif(p_size,''), coalesce(nullif(p_size_bot,''), nullif(p_size,''))) returning * into m;
 if n > 0 then perform _notify(_ids(array['회장']), '가입 신청', m.name||'님이 가입을 신청했습니다', '#/me'); end if;
 return jsonb_build_object('ok',true,'approved',m.approved);
end $$;

-- 로그인: 알림 앱과 사이트(브라우저)는 따로 로그인 유지 (각각 1곳씩만). 같은 종류에서 새로 로그인하면 이전 것은 해제
alter table sessions add column if not exists kind text default 'web';
drop function if exists login(text, text);
create or replace function login(p_name text, p_pw text, p_kind text default 'web') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare m members; t uuid; k text := case when p_kind = 'app' then 'app' else 'web' end;
begin
 select * into m from members where name = trim(coalesce(p_name,''));
 if m.id is null then return _err('이름 또는 비밀번호가 틀립니다'); end if;
 -- 로그인 보호: 5번 틀리면 10분 잠금
 if m.lock_until is not null and m.lock_until > now() then
 return _err('비밀번호를 5번 틀려 잠겼습니다. '||ceil(extract(epoch from m.lock_until - now())/60)::int||'분 뒤에 다시 시도하세요');
 end if;
 if m.pw <> crypt(coalesce(p_pw,''), m.pw) then
 update members set fail_count = case when coalesce(fail_count,0) + 1 >= 5 then 0 else coalesce(fail_count,0) + 1 end,
 lock_until = case when coalesce(fail_count,0) + 1 >= 5 then now() + interval '10 minutes' else lock_until end where id = m.id;
 if coalesce(m.fail_count,0) + 1 >= 5 then return _err('비밀번호를 5번 틀려 10분간 잠겼습니다'); end if;
 return _err('이름 또는 비밀번호가 틀립니다 ('||(coalesce(m.fail_count,0)+1)||'/5)');
 end if;
 update members set fail_count = 0, lock_until = null where id = m.id;
 if m.left_at is not null then return _err('탈퇴 처리된 회원입니다. 회장에게 문의하세요'); end if;
 if not m.approved then return _err('회장 승인 대기 중입니다'); end if;
 -- 중복 로그인 방지: 같은 종류(앱/사이트)의 다른 기기 로그인은 자동 해제
 if exists(select 1 from sessions where member_id = m.id and coalesce(kind,'web') = k) then
 delete from sessions where member_id = m.id and coalesce(kind,'web') = k;
 perform _notify(array[m.id], '새 기기에서 로그인됨', case when k='app' then '다른 휴대폰의 알림 앱' else '다른 브라우저(사이트)' end || '에서 로그인해 이전 기기는 자동 로그아웃되었습니다. 본인이 아니라면 바로 비밀번호를 바꾸세요', '#/me');
 end if;
 insert into sessions(member_id, kind) values(m.id, k) returning token into t;
 return jsonb_build_object('token',t);
end $$;

-- 프로필 사진 주소는 우리 저장소 주소만 허용
create or replace function _photo_ok(u text) returns boolean language sql immutable as $$
 select u is null or (length(u) < 300 and u ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/files/[A-Za-z0-9/_.-]+$') $$;

-- 선거 단계 계산: rec(추천 중) · confirm(추천 마감, 회장 확정 대기) · vote(투표 중) · result(결과)
create or replace function _ephase(e elections) returns text language sql stable as $$
 select case when e.phase='rec' and (e.rec_until is null or e.rec_until > now()) then 'rec'
 when e.phase='rec' then 'confirm'
 when e.phase='vote' and e.vote_until > now() then 'vote'
 else 'result' end $$;

-- 직책별 결과 (가장 최근 투표 차수 기준). 후보 1명은 찬성 > 반대 일 때 당선, 기권은 승패에 안 셈
create or replace function _eresult(eid bigint) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare e elections; pos text; r int; res jsonb := '[]'; rws jsonb; top int; ntop int; one boolean; win bigint; st text; yn int; nn int;
begin
 select * into e from elections where id=eid;
 foreach pos in array e.positions loop
 select max(c.round) into r from candidates c where c.election_id=eid and c.position=pos;
 if r is null then res := res || jsonb_build_array(jsonb_build_object('position',pos,'status','none','rows','[]'::jsonb)); continue; end if;
 one := (select count(*) from candidates c where c.election_id=eid and c.round=r and c.position=pos) = 1;
 select coalesce(jsonb_agg(jsonb_build_object('choice',t.choice,'n',t.n,'name',m.name,'photo',m.photo) order by t.n desc, t.choice),'[]') into rws
 from tallies t left join members m on m.id::text = t.choice
 where t.election_id=eid and t.round=r and t.position=pos;
 win := null;
 if one then
 select coalesce(sum(t.n) filter (where t.choice ~ '^\d+$'),0), coalesce(sum(t.n) filter (where t.choice='no'),0) into yn, nn
 from tallies t where t.election_id=eid and t.round=r and t.position=pos;
 if yn > nn then select c.candidate_id into win from candidates c where c.election_id=eid and c.round=r and c.position=pos; end if;
 st := case when win is not null then 'win' else 'rejected' end;
 else
 select max(t.n) into top from tallies t where t.election_id=eid and t.round=r and t.position=pos and t.choice ~ '^\d+$';
 select count(*) into ntop from tallies t where t.election_id=eid and t.round=r and t.position=pos and t.choice ~ '^\d+$' and t.n=top;
 if coalesce(top,0)=0 then st := 'none';
 elsif ntop > 1 then st := 'tie';
 else st := 'win'; select t.choice::bigint into win from tallies t where t.election_id=eid and t.round=r and t.position=pos and t.choice ~ '^\d+$' and t.n=top; end if;
 end if;
 res := res || jsonb_build_array(jsonb_build_object('position',pos,'round',r,'single',one,'rows',rws,'status',st,'winner',win,
 'winner_name',(select name from members where id=win),'winner_photo',(select photo from members where id=win)));
 end loop;
 return res;
end $$;

-- 취임일(apply_on, 기본 다음 해 1월 1일)이 되면 당선자 직책을 자동으로 바꿈. 동점이 남아 있으면 재투표 끝날 때까지 보류
create or replace function _elect_apply() returns void language plpgsql security definer set search_path=public as $$
declare e elections; x jsonb;
begin
 for e in select * from elections where not applied and phase='vote' and vote_until < now()
 and apply_on <= (now() at time zone 'Asia/Shanghai')::date loop
 if exists(select 1 from jsonb_array_elements(_eresult(e.id)) r where r->>'status' = 'tie') then continue; end if;
 -- 아래 직책부터 적용 → 한 사람이 두 직책에 당선되면 높은 직책(회장)이 남음
 for x in select v from jsonb_array_elements(_eresult(e.id)) with ordinality as t(v, i) order by i desc loop
 if x->>'status' = 'win' then
 update members set role='회원' where role = x->>'position' and id <> (x->>'winner')::bigint;
 update members set role = x->>'position' where id = (x->>'winner')::bigint;
 perform _notify(array[(x->>'winner')::bigint], '임원 취임', (x->>'position')||'(으)로 취임했습니다', '#/me');
 end if;
 end loop;
 update elections set applied=true where id=e.id;
 end loop;
exception when others then null;  -- 자동 적용에 문제가 생겨도 사이트 사용은 막지 않음
end $$;
revoke all on function _elect_apply() from public, anon, authenticated;

-- 공지 한 줄 (홈·목록 공통): 참가 신청·선거 상태까지 포함
create or replace function _nrow(n notices, mid bigint, staff boolean) returns jsonb language sql stable security definer set search_path=public as $$
 select to_jsonb(n) || jsonb_build_object(
 'ended', (n.until is not null and n.until < (now() at time zone 'Asia/Shanghai')::date),
 'open', (n.kind='signup' and not coalesce(n.closed,false) and (n.signup_until is null or n.signup_until > now())),
 'mine', exists(select 1 from signups s where s.notice_id=n.id and s.member_id=mid),
 'cnt', case when staff then (select count(*) from signups s where s.notice_id=n.id) end,
 'el', (select jsonb_build_object('phase', _ephase(e), 'rec_until', e.rec_until, 'vote_until', e.vote_until,
 'done', case _ephase(e) when 'rec' then exists(select 1 from nominations x where x.election_id=e.id and x.member_id=mid)
 when 'vote' then exists(select 1 from voted v where v.election_id=e.id and v.round=e.round and v.member_id=mid)
 else false end)
 from elections e where e.id=n.election_id)) $$;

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
select '1/2 설치 완료 — 이어서 setup2.sql 실행' as result;
