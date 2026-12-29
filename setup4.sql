-- 4/4: 회원 관리 권한 · 장기 게스트 · 공지 투표 · 결제 라인 (setup3.sql 다음에 실행)
-- ===== 회원 관리 권한 분리 + 장기 게스트 (12/22) =====
-- 회장: 전부 · 부회장: 회장 계정 빼고 관리 + 가입 승인 · 총무: 회원↔게스트 전환, 비밀번호 초기화, 등번호·사이즈 (승인 없음)

-- 게스트 전환 정리: 회비 멈춤 · 지급품/추천 보상 알림 지우기 · 다시 회원이 되면 회비 재개
create or replace function _guest_switch() returns trigger language plpgsql security definer set search_path=public as $$
declare jm text; cm text; fresh boolean;
begin
 cm := to_char(now() at time zone 'Asia/Shanghai','YYYY-MM');
 jm := to_char(new.created_at at time zone 'Asia/Shanghai','YYYY-MM');
 if new.role = '게스트' and (tg_op = 'INSERT' or old.role is distinct from '게스트') then
  -- 가입한 달이거나 회비를 한 번도 안 냈으면 처음부터 게스트로 봄 (실수로 회원 가입한 경우), 아니면 다음 달부터
  fresh := jm >= cm or not exists(select 1 from dues d where d.member_id = new.id and d.status in ('납부','연납'));
  if not exists(select 1 from dues_pause z where z.member_id = new.id and z.guest and z.to_ym = '9999-12') then
   insert into dues_pause(member_id, from_ym, to_ym, reason, by_name, guest)
   values(new.id, case when fresh then jm else to_char((now() at time zone 'Asia/Shanghai') + interval '1 month','YYYY-MM') end, '9999-12', '게스트', '', true);
  elsif fresh then
   update dues_pause set from_ym = least(from_ym, jm) where member_id = new.id and guest and to_ym = '9999-12';
  end if;
  delete from notis where title = '신입 회원 지급품 준비' and body like new.name || '님 가입 · %';
  if new.ref_paid_at is null then
   delete from notis where title = '추천 보상 확인' and body like '%추천으로 ' || new.name || '님 가입%';
  end if;
 elsif tg_op = 'UPDATE' and old.role = '게스트' and new.role <> '게스트' then
  update dues_pause set to_ym = to_char((now() at time zone 'Asia/Shanghai') - interval '1 month','YYYY-MM') where member_id = new.id and guest and to_ym = '9999-12';  -- 정식 회원이 된 달부터 회비
  delete from dues_pause where member_id = new.id and guest and from_ym > to_ym;
 end if;
 return null;
end $$;
drop trigger if exists guest_switch on members;
create trigger guest_switch after insert or update of role on members for each row execute function _guest_switch();

-- ===== 앱 버전 관리 (12/29): 앱으로 접속하면 버전을 기록 · 회원 관리에서 설치 현황 =====
alter table members add column if not exists app_ver int;
alter table members add column if not exists app_seen timestamptz;
create or replace function appver(p_token text, p_ver int) returns jsonb
language plpgsql security definer set search_path=public as $$
declare me members;
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
  where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if p_ver is null or p_ver < 1 or p_ver > 100000 then return _err('버전 오류'); end if;
 update members set app_ver = p_ver, app_seen = now() where id = me.id;
 return jsonb_build_object('ok', true);
end $$;
grant execute on function appver(text,int) to anon, authenticated;

alter table reqs add column if not exists anon boolean default false;
alter table reqs add column if not exists secret boolean default false;
alter table reqs add column if not exists edited_at timestamptz;
create or replace function mem(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; t members; boss boolean; vice boolean; sec boolean; nr text; xid bigint; rq reqs;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 p_d := coalesce(p_d,'{}');

 -- 건의(요청사항): 게스트 포함 누구나
 if p_action = 'req' then
  if coalesce(trim(p_d->>'title'),'') = '' then return _err('제목을 입력하세요'); end if;
  insert into reqs(by_id,by_name,title,body,anon,secret) values(me.id, me.name, left(trim(p_d->>'title'),200), left(coalesce(p_d->>'body',''),5000),
   coalesce((p_d->>'anon')::boolean,false), coalesce((p_d->>'secret')::boolean,false)) returning id into xid;
  perform _notify(_ids(array['회장','부회장','총무','감독','코치']), case when coalesce((p_d->>'secret')::boolean,false) then '회원 요청사항 (🔒 비밀글)' else '회원 요청사항' end,
   case when coalesce((p_d->>'anon')::boolean,false) then '익명' else me.name end||': '||trim(p_d->>'title'), '#/req/'||xid);
  return jsonb_build_object('id', xid);
 end if;

 -- 요청사항 목록 (누구나) · 보존기간: '완료' 처리 후 90일 지나면 자동 삭제
 if p_action = 'reqs' then
  delete from reqs where status = '완료' and coalesce(updated_at, created_at) < now() - interval '90 days';
  return jsonb_build_object('keep_days', 90, 'list', coalesce((select jsonb_agg(z) from (
   -- 비밀글: 작성자·운영진만 내용 · 익명: 이름 숨김
   select id, status, created_at, updated_at, edited_at, coalesce(anon,false) anon, coalesce(secret,false) secret, mine, locked,
    case when locked then '🔒 비밀글입니다' else title end as title, case when locked then null else body end as body,
    case when locked then null else reply end as reply, case when locked then null else replied_by end as replied_by,
    case when coalesce(anon,false) then case when mine then '익명 (나)' when coalesce(me.dev,false) then '익명 · '||by_name else '익명' end else by_name end as by_name,
    case when status = '완료' then coalesce(updated_at, created_at) + interval '90 days' end as del_at
   from (select r.*, coalesce(r.by_id = me.id, false) as mine,
     coalesce(r.secret,false) and r.by_id is distinct from me.id and not (me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false)) as locked
    from reqs r) r2 order by id desc limit 300) z),'[]'::jsonb));
 end if;
 -- 내 요청 고치기('완료' 전까지, 작성자) · 지우기(작성자 또는 운영진)
 if p_action in ('req_edit','req_del') then
  select * into rq from reqs where id = (p_d->>'id')::bigint;
  if rq.id is null then return _err('없는 요청입니다'); end if;
  if p_action = 'req_edit' then
   if rq.by_id is distinct from me.id then return _err('작성한 사람만 고칠 수 있어요'); end if;
   if rq.status = '완료' then return _err('완료된 요청은 고칠 수 없어요'); end if;
   if coalesce(trim(p_d->>'title'),'') = '' then return _err('제목을 입력하세요'); end if;
   update reqs set title = left(trim(p_d->>'title'),200), body = left(coalesce(p_d->>'body',''),5000), edited_at = now() where id = rq.id;
  else
   if rq.by_id is distinct from me.id and not (me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false)) then return _err('작성한 사람이나 운영진만 지울 수 있어요'); end if;
   delete from reqs where id = rq.id;
  end if;
  return jsonb_build_object('ok', true);
 end if;

 boss := me.role = '회장' or coalesce(me.dev,false);
 vice := me.role = '부회장';
 sec := me.role = '총무';
 if not (boss or vice or sec) then return _err('회장·부회장·총무만 회원 관리를 할 수 있습니다'); end if;

 if p_action = 'list' then
  return jsonb_build_object('perm', jsonb_build_object('boss', boss, 'vice', vice, 'sec', sec, 'dev', coalesce(me.dev,false)),
   'users', coalesce((select jsonb_agg(t2) from (
    select id,name,role,position,approved,coalesce(video_admin,false) video_admin,photo,coalesce(dev,false) dev,birth,left_at,back_no,size,size_bot,app_ver,app_seen
    from members order by approved, id) t2),'[]'::jsonb));
 end if;

 xid := (p_d->>'id')::bigint;
 select * into t from members where id = xid;
 if t.id is null then return _err('없는 회원입니다'); end if;
 if t.dev and not coalesce(me.dev,false) then return _err('개발자(최고 관리자) 계정은 바꿀 수 없습니다'); end if;
 if t.id = me.id then return _err('본인 계정은 여기서 바꿀 수 없습니다'); end if;
 -- 부회장은 회장 계정을, 총무는 회장·부회장 계정을 건드릴 수 없음
 if not boss and (t.role = '회장' or (sec and t.role = '부회장')) then return _err(t.role||' 계정은 회장만 바꿀 수 있습니다'); end if;

 if p_action = 'approve' then
  if not (boss or vice) then return _err('가입 승인은 회장·부회장만 할 수 있습니다'); end if;
  if t.approved then return _err('이미 승인된 회원입니다'); end if;
  if coalesce((p_d->>'guest')::boolean,false) and t.role <> '게스트' then
   update members set role = '게스트' where id = t.id;
  end if;
  update members set approved = true where id = t.id;
  perform _notify(array[t.id], '가입 승인', '축구회 가입이 승인되었습니다', '#/');
  return jsonb_build_object('ok',true);

 elsif p_action = 'reject' then
  if not (boss or vice) then return _err('가입 거절은 회장·부회장만 할 수 있습니다'); end if;
  if t.approved then return _err('가입 신청 중인 사람만 거절할 수 있습니다'); end if;
  delete from members where id = t.id;
  return jsonb_build_object('ok',true);

 elsif p_action = 'pending_guest' then
  -- 승인 전에 게스트/회원 바꾸기 (승인은 회장·부회장, 바꾸기는 총무도)
  if t.approved then return _err('이미 승인된 회원입니다'); end if;
  update members set role = case when coalesce((p_d->>'guest')::boolean,true) then '게스트' else '회원' end where id = t.id;
  return jsonb_build_object('ok',true);

 elsif p_action = 'role' then
  nr := p_d->>'role';
  if nr not in ('부회장','총무','감독','코치','회원','게스트') then return _err('회장은 회장 인계로만 바꿀 수 있습니다'); end if;
  if nr = t.role then return jsonb_build_object('ok',true); end if;
  if not boss and (nr = '부회장' or t.role = '부회장') then return _err('부회장 지정은 회장만 할 수 있습니다'); end if;
  if sec and not (nr in ('회원','게스트') and t.role in ('회원','게스트')) then return _err('총무는 회원↔게스트 전환만 할 수 있습니다'); end if;
  update members set role = nr where id = t.id;
  perform _notify(array[t.id], '역할 변경', nr||'(으)로 지정되었습니다', '#/me');
  return jsonb_build_object('ok',true);

 elsif p_action = 'pw' then
  if length(coalesce(p_d->>'pw','')) < 4 then return _err('비밀번호는 4자 이상'); end if;
  update members set pw = crypt(p_d->>'pw', gen_salt('bf')), pw_reset = true where id = t.id;
  delete from sessions where member_id = t.id;
  return jsonb_build_object('ok',true);

 elsif p_action = 'size' then
  if nullif(p_d->>'back_no','') is not null and p_d->>'back_no' !~ '^\d{1,3}$' then return _err('등번호는 숫자 3자리까지'); end if;
  if nullif(p_d->>'size','') is not null and not _size_ok(p_d->>'size') or nullif(p_d->>'size_bot','') is not null and not _size_ok(p_d->>'size_bot') then return _err('사이즈를 다시 고르세요'); end if;
  update members set back_no = nullif(p_d->>'back_no',''), size = nullif(p_d->>'size',''), size_bot = coalesce(nullif(p_d->>'size_bot',''), nullif(p_d->>'size','')) where id = t.id;
  return jsonb_build_object('ok',true);

 elsif p_action in ('position','video') then
  if not boss then return _err('회장만 바꿀 수 있습니다'); end if;
  if p_action = 'position' then update members set position = left(coalesce(p_d->>'position',''),20) where id = t.id;
  else
   update members set video_admin = coalesce((p_d->>'on')::boolean,false) where id = t.id;
   if coalesce((p_d->>'on')::boolean,false) then perform _notify(array[t.id], '영상 관리 권한', '경기 영상 가져오기·정리 권한이 생겼습니다', '#/videos'); end if;
  end if;
  return jsonb_build_object('ok',true);

 elsif p_action in ('leave','restore') then
  if not (boss or vice) then return _err('탈퇴 처리는 회장·부회장만 할 수 있습니다'); end if;
  if p_action = 'leave' then
   update members set left_at = current_date, role = case when role in ('부회장','총무','감독','코치') then '회원' else role end, video_admin = false where id = t.id;
   delete from sessions where member_id = t.id;
  else update members set left_at = null where id = t.id; end if;
  return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function mem(text,text,jsonb) to anon, authenticated;

-- ===== 공지 투표 (12/22): 운영진이 공지에 투표를 넣음 · 정식 회원만 투표 (게스트는 결과만) =====
create table if not exists npolls(
 notice_id bigint primary key references notices(id) on delete cascade,
 options jsonb not null, multi boolean default false, anon boolean default false,
 deadline timestamptz, closed boolean default false, reminded boolean default false,
 by_id bigint, created_at timestamptz default now());
create table if not exists npvotes(
 notice_id bigint references npolls(notice_id) on delete cascade, member_id bigint references members(id) on delete cascade,
 name text, choices int[] not null, at timestamptz default now(), primary key(notice_id, member_id));
alter table npolls enable row level security;
alter table npvotes enable row level security;

create or replace function _np_open(p npolls) returns boolean language sql stable as $$
 select not coalesce(p.closed,false) and (p.deadline is null or p.deadline > now()) $$;

create or replace function npoll(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public as $$
declare me members; staff boolean; p npolls; n notices; xid bigint; ch int[]; k int; nopt int; elig int;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 p_d := coalesce(p_d,'{}');
 staff := me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false);
 elig := (select count(*) from members where approved and left_at is null and not coalesce(dev,false) and role <> '게스트');

 if p_action = 'list' then
  return jsonb_build_object('list', coalesce((select jsonb_agg(jsonb_build_object('id', q.notice_id, 'open', _np_open(q), 'deadline', q.deadline,
   'voted', exists(select 1 from npvotes v where v.notice_id = q.notice_id and v.member_id = me.id))) from npolls q),'[]'::jsonb),
   'can_vote', me.role <> '게스트' and not coalesce(me.dev,false));
 end if;

 if p_action = 'get' then
  select * into p from npolls where notice_id = (p_d->>'id')::bigint;
  if p.notice_id is null then return jsonb_build_object('poll', null); end if;
  return jsonb_build_object('poll', jsonb_build_object(
   'options', p.options, 'multi', p.multi, 'anon', p.anon, 'deadline', p.deadline, 'open', _np_open(p),
   'voters', (select count(*) from npvotes where notice_id = p.notice_id), 'eligible', elig,
   'counts', (select jsonb_agg((select count(*) from npvotes v where v.notice_id = p.notice_id and i - 1 = any(v.choices)) order by i)
     from generate_series(1, jsonb_array_length(p.options)) i),
   'names', case when p.anon then null else (select jsonb_agg(coalesce((select jsonb_agg(v.name order by v.at) from npvotes v where v.notice_id = p.notice_id and i - 1 = any(v.choices)),'[]'::jsonb) order by i)
     from generate_series(1, jsonb_array_length(p.options)) i) end,
   'missing', case when staff and not p.anon then (select jsonb_agg(m.name order by m.name) from members m where m.approved and m.left_at is null and not coalesce(m.dev,false) and m.role <> '게스트'
     and not exists(select 1 from npvotes v where v.notice_id = p.notice_id and v.member_id = m.id)) end,
   'mine', (select to_jsonb(choices) from npvotes where notice_id = p.notice_id and member_id = me.id),
   'can_vote', me.role <> '게스트' and not coalesce(me.dev,false), 'edit', staff));
 end if;

 if p_action = 'vote' then
  if me.role = '게스트' or coalesce(me.dev,false) then return _err('투표는 회원만 할 수 있어요'); end if;
  select * into p from npolls where notice_id = (p_d->>'id')::bigint;
  if p.notice_id is null or not _np_open(p) then return _err('마감된 투표입니다'); end if;
  nopt := jsonb_array_length(p.options);
  select array_agg(distinct x::int order by x::int) into ch from jsonb_array_elements_text(coalesce(p_d->'choices','[]')) x;
  if ch is null then delete from npvotes where notice_id = p.notice_id and member_id = me.id; return jsonb_build_object('ok',true); end if;
  if not p.multi and array_length(ch,1) > 1 then return _err('하나만 고를 수 있어요'); end if;
  foreach k in array ch loop if k < 0 or k >= nopt then return _err('잘못된 선택'); end if; end loop;
  insert into npvotes(notice_id, member_id, name, choices) values(p.notice_id, me.id, me.name, ch)
   on conflict(notice_id, member_id) do update set choices = excluded.choices, name = excluded.name, at = now();
  return jsonb_build_object('ok',true);
 end if;

 if not staff then return _err('운영진만 할 수 있습니다'); end if;

 if p_action = 'save' then
  if coalesce(trim(p_d->>'title'),'') = '' then return _err('제목을 입력하세요'); end if;
  nopt := (select count(*) from jsonb_array_elements_text(coalesce(p_d->'options','[]')) o where trim(o) <> '');
  xid := nullif(p_d->>'id','')::bigint;
  if xid is null then
   if nopt < 2 or nopt > 10 then return _err('선택지는 2~10개로 입력하세요'); end if;
   insert into notices(title, body, pinned, until, by_name, kind)
   values(left(trim(p_d->>'title'),100), left(coalesce(p_d->>'body',''),5000), coalesce((p_d->>'pinned')::boolean,false), nullif(p_d->>'until','')::date, me.name, 'notice')
   returning id into xid;
   insert into npolls(notice_id, options, multi, anon, deadline, by_id)
   values(xid, (select jsonb_agg(left(trim(o),60)) from jsonb_array_elements_text(p_d->'options') o where trim(o) <> ''),
    coalesce((p_d->>'multi')::boolean,false), coalesce((p_d->>'anon')::boolean,false), nullif(p_d->>'deadline','')::timestamptz, me.id);
  else
   select * into p from npolls where notice_id = xid;
   if p.notice_id is null then return _err('투표가 없는 공지입니다'); end if;
   update notices set title = left(trim(p_d->>'title'),100), body = left(coalesce(p_d->>'body',''),5000), pinned = coalesce((p_d->>'pinned')::boolean,false),
    until = nullif(p_d->>'until','')::date, updated_at = now() where id = xid;
   update npolls set deadline = nullif(p_d->>'deadline','')::timestamptz,
    reminded = case when nullif(p_d->>'deadline','')::timestamptz is distinct from p.deadline then false else reminded end where notice_id = xid;
   -- 아무도 투표하지 않았을 때만 선택지·방식 변경
   if not exists(select 1 from npvotes where notice_id = xid) then
    if nopt < 2 or nopt > 10 then return _err('선택지는 2~10개로 입력하세요'); end if;
    update npolls set options = (select jsonb_agg(left(trim(o),60)) from jsonb_array_elements_text(p_d->'options') o where trim(o) <> ''),
     multi = coalesce((p_d->>'multi')::boolean,false), anon = coalesce((p_d->>'anon')::boolean,false) where notice_id = xid;
   end if;
  end if;
  if coalesce((p_d->>'notify')::boolean,false) then perform _notify(_ids(null), '🗳 투표', left(trim(p_d->>'title'),100), '#/notice/'||xid); end if;
  return jsonb_build_object('ok',true,'id',xid);
 end if;

 if p_action = 'close' then
  update npolls set closed = true where notice_id = (p_d->>'id')::bigint;
  return jsonb_build_object('ok',true);
 end if;
 if p_action = 'del' then
  delete from notices where id = (p_d->>'id')::bigint and exists(select 1 from npolls where notice_id = (p_d->>'id')::bigint);
  return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function npoll(text,text,jsonb) to anon, authenticated;

-- 마감 3시간 전: 아직 안 한 회원에게 한 번 더 알림
create or replace function _npoll_tick() returns void language plpgsql security definer set search_path=public as $$
declare q npolls; t text;
begin
 for q in select * from npolls where not closed and not reminded and deadline > now() and deadline <= now() + interval '3 hours' loop
  select title into t from notices where id = q.notice_id;
  perform _notify(array(select m.id from members m where m.approved and m.left_at is null and not coalesce(m.dev,false) and m.role <> '게스트'
   and not exists(select 1 from npvotes v where v.notice_id = q.notice_id and v.member_id = m.id)),
   '🗳 투표 마감 임박', coalesce(t,'투표')||' · '||to_char(q.deadline at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' 마감', '#/notice/'||q.notice_id);
  update npolls set reminded = true where notice_id = q.notice_id;
 end loop;
exception when others then null;
end $$;
revoke all on function _npoll_tick() from public, anon, authenticated;
do $cron4$ begin
 create extension if not exists pg_cron with schema pg_catalog;
 perform cron.schedule('wkfc-npoll', '*/10 * * * *', 'select public._npoll_tick()');
exception when others then raise notice '투표 마감 알림 예약 실패: %', sqlerrm;
end $cron4$;

-- ===== 경기 후 출석 확인 · 노쇼 (12/29): 참석 눌렀는데 안 온 사람을 운영진이 체크 → 출석·시상·MVP에서 빠짐 · 노쇼 기록은 운영진만 =====
alter table matches add column if not exists att_checked_at timestamptz;
alter table matches add column if not exists att_checked_by text;
alter table matches add column if not exists att_noti boolean default false;

create or replace function noshow(p_token text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public as $$
declare me members; x matches; ids bigint[]; y int;
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
  where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if not (me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false)) then return _err('운영진만 볼 수 있어요'); end if;

 if coalesce(p_d->>'act','') = 'stats' then
  y := coalesce(nullif(p_d->>'year','')::int, extract(year from now() at time zone 'Asia/Shanghai')::int);
  return jsonb_build_object('year', y,
   'checked', (select count(*) from matches where att_checked_at is not null and not coalesce(canceled,false)
     and extract(year from starts_at at time zone 'Asia/Shanghai') = y),
   'list', coalesce((select jsonb_agg(t order by t.cnt desc, t.name) from (
     select m.id, m.name, m.photo, count(*) cnt,
      jsonb_agg(to_char(x2.starts_at at time zone 'Asia/Shanghai','MM/DD') order by x2.starts_at) dates
     from attends a join matches x2 on x2.id = a.match_id join members m on m.id = a.member_id
     where a.status = '노쇼' and not coalesce(x2.canceled,false) and extract(year from x2.starts_at at time zone 'Asia/Shanghai') = y
     group by m.id, m.name, m.photo) t),'[]'::jsonb));
 end if;

 -- 출석 확인 저장: ids = 안 온 사람 (참석자 중에서). 빠진 사람은 다시 참석으로
 select * into x from matches where id = (p_d->>'id')::bigint;
 if x.id is null then return _err('없는 경기입니다'); end if;
 if coalesce(x.canceled,false) then return _err('취소된 경기입니다'); end if;
 if x.starts_at > now() then return _err('경기가 시작된 뒤에 확인할 수 있어요'); end if;
 ids := coalesce(array(select (v)::bigint from jsonb_array_elements_text(case when jsonb_typeof(p_d->'ids') = 'array' then p_d->'ids' else '[]'::jsonb end) v), '{}');
 update attends set status = case when member_id = any(ids) then '노쇼' else '참석' end
  where match_id = x.id and status in ('참석','노쇼');
 update matches set att_checked_at = now(), att_checked_by = me.name, att_noti = true where id = x.id;
 return jsonb_build_object('ok', true, 'noshow', (select count(*) from attends where match_id = x.id and status = '노쇼'));
end $$;
grant execute on function noshow(text,jsonb) to anon, authenticated;

-- 경기 2시간 뒤: 운영진에게 출석 확인 알림 (한 번)
create or replace function _attcheck_tick() returns void language plpgsql security definer set search_path=public as $$
declare x matches;
begin
 for x in select * from matches where not coalesce(canceled,false) and not coalesce(att_noti,false) and att_checked_at is null
   and starts_at < now() - interval '2 hours' and starts_at > now() - interval '3 days'
   and exists(select 1 from attends a where a.match_id = matches.id and a.status = '참석') loop
  perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '✅ 출석 확인',
   to_char(x.starts_at at time zone 'Asia/Shanghai','MM/DD')||' '||coalesce(x.title,'경기')||' · 참석 누르고 안 온 사람만 체크해 주세요', '#/match/'||x.id);
  update matches set att_noti = true where id = x.id;
 end loop;
exception when others then null;
end $$;
revoke all on function _attcheck_tick() from public, anon, authenticated;
do $cron5$ begin
 create extension if not exists pg_cron with schema pg_catalog;
 perform cron.schedule('wkfc-attcheck', '*/10 * * * *', 'select public._attcheck_tick()');
exception when others then raise notice '출석 확인 알림 예약 실패: %', sqlerrm;
end $cron5$;

-- ===== 구장 관리 (12/29): 감독·코치가 구장 이름·주소 추가·수정 · 이름을 바꾸면 경기 기록도 함께 · 사용권 기록이 있으면 삭제 막기 =====
create or replace function venue(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public as $$
declare me members; xid bigint; nm text; ad text; old venues;
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
  where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if not (me.role in ('감독','코치') or coalesce(me.dev,false)) then return _err('구장 관리는 감독·코치만 할 수 있어요'); end if;
 if p_action = 'list' then
  return jsonb_build_object('list', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'address', v.address,
    'games', (select count(*) from matches x where trim(x.venue) = v.name and not coalesce(x.canceled,false)),
    'packs', exists(select 1 from venue_packs k where k.venue_id = v.id)) order by v.updated_at desc) from venues v),'[]'::jsonb));
 end if;
 xid := nullif(p_d->>'id','')::bigint;
 if p_action = 'save' then
  nm := left(trim(coalesce(p_d->>'name','')),40); ad := left(trim(coalesce(p_d->>'address','')),200);
  if nm = '' then return _err('구장 이름을 입력하세요'); end if;
  if exists(select 1 from venues where name = nm and id is distinct from xid) then return _err('이미 있는 구장 이름입니다'); end if;
  if xid is null then
   insert into venues(name, address) values(nm, ad) returning id into xid;
  else
   select * into old from venues where id = xid;
   if old.id is null then return _err('없는 구장입니다'); end if;
   update venues set name = nm, address = ad, updated_at = now() where id = xid;
   -- 이름이 바뀌면 지난·앞으로 경기의 구장 이름도 함께 (사용권 차감이 이어지게) · 앞으로 경기는 주소도 새로
   update matches set venue = nm where trim(venue) = old.name and old.name <> nm;
   update matches set address = ad where trim(venue) = nm and starts_at > now() and ad <> '';
  end if;
  return jsonb_build_object('ok', true, 'id', xid);
 end if;
 if p_action = 'del' then
  if exists(select 1 from venue_packs where venue_id = xid) then return _err('구장 사용권 기록이 있어서 지울 수 없어요. 이름만 바꿔 주세요'); end if;
  delete from venues where id = xid;
  return jsonb_build_object('ok', true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function venue(text,text,jsonb) to anon, authenticated;
-- ===== 보안 강화: 외부에서 직접 부를 수 있는 함수·테이블을 앱이 쓰는 것만 남김 =====
do $$ declare f record; s text; begin
 -- 1) public 스키마 함수 실행 권한을 모두 회수 (확장 기능 소유 함수는 제외)
 for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e') loop
  execute format('revoke all on function %s from public, anon, authenticated', f.sig);
 end loop;
 -- 2) 앱·자동화가 실제로 부르는 입구 함수만 다시 허용
 foreach s in array array['ping()','login(text,text,text)','api(text,text,jsonb)','video_sync(text,jsonb,jsonb)',
   'back_taken(text)','ride(text,text,jsonb)','ledger(text,integer)','webpush(text,text,jsonb)','webpush_work(text,text,jsonb)',
   'ops(text,text,jsonb)','leaving(text)','settle(text,text,jsonb)','guest_pub(text,jsonb)','guests(text,text,jsonb)',
   'awards(text,text,jsonb)','register(text,text,text,text,text,text,text,text,boolean)','refs(text,text,jsonb)',
   'meetups(text,text,jsonb)','vc(text,text,jsonb)','duespay(text,text,jsonb)','payok(text,jsonb)','appver(text,integer)',
   'mem(text,text,jsonb)','npoll(text,text,jsonb)','noshow(text,jsonb)','venue(text,text,jsonb)','rules_doc(text)'] loop
  if to_regprocedure(s) is not null then execute format('grant execute on function %s to anon, authenticated', s); end if;
 end loop;
 -- 3) 모든 테이블 RLS 켜기 + 익명 키로 테이블 직접 읽기/쓰기 차단 (앱은 함수로만 접근)
 for f in select c.oid::regclass as t from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind in ('r','p') loop
  execute format('alter table %s enable row level security', f.t);
 end loop;
 execute 'revoke all on all tables in schema public from anon, authenticated';
 execute 'revoke all on all sequences in schema public from anon, authenticated';
 -- 4) 앞으로 새로 만드는 함수·테이블도 기본은 잠금 (필요한 것만 명시적으로 허용)
 execute 'alter default privileges in schema public revoke all on tables from anon, authenticated';
 execute 'alter default privileges in schema public revoke all on sequences from anon, authenticated';
 execute 'alter default privileges in schema public revoke execute on functions from anon, authenticated';
 execute 'alter default privileges revoke execute on functions from public';
end $$;

select '4/4 설치 완료' as result;
