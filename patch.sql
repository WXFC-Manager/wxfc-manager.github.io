-- 패치 (12/29 오후 이후 새 변경분만): 앱 버전 관리 + 요청사항 수정·보존기간·익명·비밀글
-- 12/29까지의 변경(patch.sql · patch2.sql · patch3.sql)은 모두 적용 확인됨 (verify.sql 21개 ✅)
set search_path=public, extensions;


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


-- ===== 요청사항 (12/29): 작성자 수정·삭제 + '완료' 후 90일 보존 =====
alter table reqs add column if not exists edited_at timestamptz;
alter table reqs add column if not exists anon boolean default false;
alter table reqs add column if not exists secret boolean default false;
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
   -- 비밀글: 작성자·운영진만 내용 · 익명: 이름 숨김 (운영진에게도, root만 작성자 확인)
   select id, status, created_at, updated_at, edited_at, coalesce(anon,false) anon, coalesce(secret,false) secret, mine, locked,
    case when locked then '🔒 비밀글입니다' else title end as title, case when locked then null else body end as body,
    case when locked then null else reply end as reply, case when locked then null else replied_by end as replied_by,
    case when coalesce(anon,false) then case when mine then '익명 (나)' when coalesce(me.dev,false) then '익명 · 작성자 '||by_name||' (root만 보임)' else '익명' end else by_name end as by_name,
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

select '설치 완료' as result;
