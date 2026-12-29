-- 패치 (12/29): 구장·상대팀 관리 + 경기 후 출석 확인·노쇼 + 12월 내년 1월 회비·연납 + 회비 내기 탭(당월·미리·연납) + 결제 라인(부회장→총무→회장) + 로그인 기기 3개 + 공지 투표 + 회원 관리 권한(회장·부회장·총무) + 장기 게스트 가입·전환 + 회비 정상 운영(총무만 면제) + 결제안 본인 결재 자동 승인
-- (12/15 이전 패치는 이미 적용됨)
set search_path=public, extensions;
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


-- ===== 결제 라인 변경 (12/27): 부회장 → 총무 → 회장 결재 → 총무 송금 =====
-- 신청자 본인 단계는 자동 승인 · 그 직책이 없으면 건너뜀 · 이미 승인한 직책은 다시 묻지 않음
create or replace function _pay_route(p pays) returns pays language plpgsql security definer set search_path=public as $$
declare r text; ar text;
begin
 select role into ar from members where id = p.applicant_id;
 foreach r in array array['부회장','총무','회장'] loop
  continue when exists(select 1 from jsonb_array_elements(coalesce(p.history,'[]')) h where h->>'role' = r and h->>'act' = '승인');
  continue when not exists(select 1 from members where approved and left_at is null and not coalesce(dev,false) and role = r);
  if ar = r then
   p.history := coalesce(p.history,'[]'::jsonb) || jsonb_build_array(jsonb_build_object('who',p.applicant,'role',r,'act','승인','comment','본인 신청 · 자동 승인','at',now()));
   continue;
  end if;
  p.status := r || '결재'; return p;
 end loop;
 p.status := '지급대기'; return p;
end $$;

create or replace function _pay_self() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.type <> '지출' or new.status <> '회장결재' then return new; end if;
 new.skip_vice := not exists(select 1 from members where approved and left_at is null and role = '부회장');
 return _pay_route(new);
end $$;
drop trigger if exists pay_self on pays;
create trigger pay_self before insert on pays for each row execute function _pay_self();

create or replace function _pay_step_noti(p pays) returns void language plpgsql security definer set search_path=public as $$
begin
 if p.status in ('부회장결재','총무결재','회장결재') then
  perform _notify(_ids(array[replace(p.status,'결재','')]), '결제안 승인 요청', p.applicant||': '||p.title||' ¥'||p.amount, '#/pay/'||p.id);
 elsif p.status = '지급대기' then
  perform _notify(_ids(array['총무']), '송금 요청', '부회장·총무·회장 결재 완료 · '||p.title||' ¥'||p.amount, '#/pay/'||p.id);
 end if;
end $$;
create or replace function _pay_self_noti() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.type = '지출' and new.status <> '회장결재' then perform _pay_step_noti(new); end if;  -- 회장결재로 시작하면 기존 알림이 감
 return null;
end $$;
drop trigger if exists pay_self_noti on pays;
create trigger pay_self_noti after insert on pays for each row execute function _pay_self_noti();

-- 결재 처리 (승인·반려): 지금 단계 직책만
create or replace function payok(p_token text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public as $$
declare me members; p pays; ok boolean; need text;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 if coalesce(p_d->>'act','') = 'todo' then
  return jsonb_build_object('todo', coalesce((select jsonb_agg(t) from (select 'pay' kind, id, title, status from pays
   where (status = '총무결재' and me.role = '총무') or (coalesce(me.dev,false) and status in ('부회장결재','총무결재','회장결재')) order by id) t),'[]'::jsonb));
 end if;
 select * into p from pays where id = (p_d->>'id')::bigint for update;
 if p.id is null then return _err('없는 항목입니다'); end if;
 if p.status not in ('부회장결재','총무결재','회장결재') then return _err('지금은 결재할 수 있는 단계가 아닙니다'); end if;
 need := replace(p.status,'결재','');
 if me.role <> need and not coalesce(me.dev,false) then return _err(need||'이(가) 결재할 차례입니다'); end if;
 if coalesce(me.dev,false) then me.role := need; end if;  -- root가 결재하면 그 단계 직책으로 기록
 ok := p_d->>'act' = 'approve';
 p.history := p.history || _hist(me, case when ok then '승인' else '반려' end, p_d->>'comment');
 if ok then p := _pay_route(p); else p.status := '반려'; p.reject_reason := coalesce(p_d->>'comment',''); end if;
 update pays set status = p.status, history = p.history, reject_reason = case when ok then '' else p.reject_reason end where id = p.id;
 if not ok then perform _notify(array[p.applicant_id], '결제안 반려', p.title, '#/pay/'||p.id);
 else
  perform _pay_step_noti(p);
  if p.status = '지급대기' then perform _notify(array[p.applicant_id], '결제안 최종 승인', p.title, '#/pay/'||p.id); end if;
 end if;
 return jsonb_build_object('ok', true, 'status', p.status);
end $$;
grant execute on function payok(text,jsonb) to anon, authenticated;

-- 진행 중인 건을 새 라인으로 옮김 (이미 승인한 직책은 그대로 인정)
do $mig$ declare q pays; n pays; begin
 for q in select * from pays where type = '지출' and status in ('회장결재','부회장결재') loop
  n := _pay_route(q);
  if n.status is distinct from q.status or n.history is distinct from q.history then
   update pays set status = n.status, history = n.history where id = q.id;
   if n.status is distinct from q.status then perform _pay_step_noti(n); end if;
  end if;
 end loop;
end $mig$;

-- ===== 장기 게스트: 지급품·추천 알림, 게스트 기능 개방, 연말 시상 후보 제외 =====
create or replace function _newbie_kit() returns trigger
language plpgsql security definer set search_path=public, extensions as $$
declare kit text; to_ids bigint[];
begin
 -- 게스트는 지급품 없음 · 게스트가 정식 회원이 되면 그때 알림
 if new.approved and not coalesce(new.dev,false) and new.left_at is null and new.kit_at is null and new.role <> '게스트'
 and (tg_op = 'INSERT' or not coalesce(old.approved,false) or old.role = '게스트') then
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
create trigger newbie_kit after insert or update of approved, role on members for each row execute function _newbie_kit();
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
 from members where approved and left_at is null and kit_at is null and not coalesce(dev,false) and role <> '게스트'),'[]'::jsonb) else '[]'::jsonb end);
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
drop function if exists register(text,text,text,text,text,text,text);
drop function if exists register(text,text,text,text,text,text,text,text);
create or replace function register(p_name text, p_pw text, p_photo text default null, p_birth text default null,
 p_back text default null, p_size text default null, p_size_bot text default null, p_ref text default null, p_guest boolean default false) returns jsonb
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
 p_guest := coalesce(p_guest,false) and n > 0;  -- 장기 게스트: 등번호·사이즈 없이 게스트로 가입 (승인은 회장·부회장)
 if p_guest then p_back := null; p_size := null; p_size_bot := null; end if;
 insert into members(name,pw,role,approved,photo,birth,back_no,size,size_bot,referrer_id)
 values(p_name, crypt(p_pw, gen_salt('bf')), case when n=0 then '회장' when p_guest then '게스트' else '회원' end, n=0, nullif(p_photo,''), b,
 nullif(p_back,''), nullif(p_size,''), coalesce(nullif(p_size_bot,''), nullif(p_size,'')), rid) returning * into m;
 if n > 0 then perform _notify(_ids(array['회장','부회장']), case when p_guest then '가입 신청 (게스트)' else '가입 신청' end, m.name||'님이 '||case when p_guest then '게스트로 ' else '' end||'가입을 신청했습니다'||coalesce(' (추천: '||(select name from members where id=rid)||')',''), '#/me/members'); end if;
 return jsonb_build_object('ok',true,'approved',m.approved);
end $$;
grant execute on function register(text,text,text,text,text,text,text,text,boolean) to anon, authenticated;
notify pgrst, 'reload schema';
create or replace function _ref_notify() returns trigger
language plpgsql security definer set search_path=public, extensions as $$
declare r members; to_ids bigint[];
begin
 if new.approved and new.referrer_id is not null and new.role <> '게스트' and new.ref_paid_at is null
  and (tg_op = 'INSERT' or not coalesce(old.approved,false) or old.role = '게스트') then  -- 게스트 가입은 보상 없음 · 정식 회원이 될 때 알림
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
create trigger ref_notify after insert or update of approved, role on members for each row execute function _ref_notify();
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
  from members m join members r on r.id=m.referrer_id where not m.approved or m.role <> '게스트' or m.ref_paid_at is not null),'[]'::jsonb), 'can', me.role in ('회장','총무') or coalesce(me.dev,false));
end $$;
grant execute on function refs(text,text,jsonb) to anon, authenticated;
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
  t := nullif(p_d->>'starts_at','')::timestamptz;
  if coalesce(trim(p_d->>'title'),'') = '' or t is null then return _err('제목과 날짜·시간을 넣어 주세요'); end if;
  if t < now() - interval '1 hour' then return _err('지난 시간으로는 만들 수 없어요'); end if;
  n := nullif(p_d->>'cap','')::int; if n is not null and (n < 2 or n > 60) then return _err('모집 인원은 2~60명'); end if;
  if nullif(p_d->>'id','') is null then
   -- 같은 사람이 같은 제목·시간으로 방금 올린 게 있으면 새로 만들지 않음 (두 번 눌림 방지)
   select * into x from meetups where by_id = me.id and title = left(trim(p_d->>'title'),40) and starts_at = t and not canceled and created_at > now() - interval '10 minutes';
   if x.id is not null then return jsonb_build_object('ok',true,'id',x.id); end if;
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
 mem as (select id, name, joined_on from members where approved and left_at is null and not coalesce(dev,false) and role <> '게스트'),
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

create or replace function mem(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; t members; boss boolean; vice boolean; sec boolean; nr text; xid bigint;
begin
 select x.* into me from sessions s join members x on x.id = s.member_id
  where s.token::text = p_token and x.approved and s.created_at > now() - interval '180 days';
 if me.id is null then return jsonb_build_object('err','다시 로그인해 주세요','auth',true); end if;
 p_d := coalesce(p_d,'{}');

 -- 건의(요청사항): 게스트 포함 누구나
 if p_action = 'req' then
  if coalesce(trim(p_d->>'title'),'') = '' then return _err('제목을 입력하세요'); end if;
  insert into reqs(by_id,by_name,title,body) values(me.id, me.name, left(trim(p_d->>'title'),200), left(coalesce(p_d->>'body',''),5000)) returning id into xid;
  perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '회원 요청사항', me.name||': '||trim(p_d->>'title'), '#/req/'||xid);
  return jsonb_build_object('id', xid);
 end if;

 boss := me.role = '회장' or coalesce(me.dev,false);
 vice := me.role = '부회장';
 sec := me.role = '총무';
 if not (boss or vice or sec) then return _err('회장·부회장·총무만 회원 관리를 할 수 있습니다'); end if;

 if p_action = 'list' then
  return jsonb_build_object('perm', jsonb_build_object('boss', boss, 'vice', vice, 'sec', sec, 'dev', coalesce(me.dev,false)),
   'users', coalesce((select jsonb_agg(t2) from (
    select id,name,role,position,approved,coalesce(video_admin,false) video_admin,photo,coalesce(dev,false) dev,birth,left_at,back_no,size,size_bot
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

-- ===== 로그인 유지 (12/27): 사이트 로그인은 기기 3개까지 · 비밀번호를 바꾸면 다른 기기 로그인 모두 해제 =====
create or replace function login(p_name text, p_pw text, p_kind text default 'web') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare m members; t uuid; k text := case when p_kind = 'app' then 'app' else 'web' end; lim int := case when p_kind = 'app' then 1 else 3 end; n int;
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
 -- 사이트(위챗·크롬 등)는 기기 3개, 알림 앱은 1개까지: 넘으면 가장 오래된 로그인 해제
 delete from sessions where member_id = m.id and created_at < now() - interval '180 days';
 select count(*) into n from sessions where member_id = m.id and coalesce(kind,'web') = k;
 if n >= lim then
  delete from sessions where token in (select token from sessions where member_id = m.id and coalesce(kind,'web') = k order by created_at limit n - lim + 1);
  perform _notify(array[m.id], '새 기기에서 로그인됨', case when k='app' then '다른 휴대폰의 알림 앱에서 로그인해 이전 기기는 자동 로그아웃되었습니다' else '네 번째 브라우저에서 로그인해 가장 오래된 기기는 자동 로그아웃되었습니다 (사이트는 3개까지)' end || '. 본인이 아니라면 바로 비밀번호를 바꾸세요', '#/me');
 end if;
 insert into sessions(member_id, kind) values(m.id, k) returning token into t;
 return jsonb_build_object('token',t);
end $$;

-- 비밀번호가 바뀌면 그 회원의 모든 로그인 해제 (바꾼 기기는 새 비밀번호로 바로 다시 로그인)
create or replace function _pw_logout() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.pw is distinct from old.pw then delete from sessions where member_id = new.id; end if;
 return null;
end $$;
drop trigger if exists pw_logout on members;
create trigger pw_logout after update of pw on members for each row execute function _pw_logout();

-- ===== 회비 납부 (12/28): 12월엔 내년 1월 회비·연납 미리 받기 · 총무 면제 =====
-- 연납 가격: 연납 기한(할인 기간)까지는 연납 금액, 지나면 정가 = 월 회비 × 12 − 그해 이미 낸 달
create or replace function _year_dl() returns date language sql stable security definer set search_path=public as $$
 select nullif(v->>'year_deadline','')::date from config where k='dues' $$;
create or replace function _year_full() returns boolean language sql stable security definer set search_path=public as $$
 select coalesce((select nullif(v->>'year_deadline','')::date from config where k='dues') < (now() at time zone 'Asia/Shanghai')::date, false) $$;
create or replace function _year_price(mid bigint, y text) returns numeric language sql stable security definer set search_path=public as $$
 select case when not _year_full() and coalesce((select (v->>'year_amount')::numeric from config where k='dues'),0) > 0
   then (select (v->>'year_amount')::numeric from config where k='dues')
   else greatest(coalesce((select (v->>'amount')::numeric from config where k='dues'),0) * 12
     - coalesce((select sum(amount) from dues where member_id = mid and ym like y||'-%' and status = '납부'),0), 0) end $$;
-- 운영진이 회비 화면에서 '연납'으로 직접 체크한 경우에도 같은 가격으로 장부 금액 맞추기
create or replace function _dues_year_fix() returns trigger language plpgsql security definer set search_path=public as $$
declare p numeric;
begin
 if new.status <> '연납' then return null; end if;
 p := _year_price(new.member_id, new.ym);
 if p > 0 and p is distinct from new.amount then
  update dues set amount = p where member_id = new.member_id and ym = new.ym;
  if new.pay_id is not null then update pays set amount = p where id = new.pay_id; end if;
 end if;
 return null;
end $$;
drop trigger if exists dues_year_fix on dues;
create trigger dues_year_fix after insert on dues for each row execute function _dues_year_fix();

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
 -- 낼 수 있는 항목: 당월 납부(이번 달) · 미리 납부(다음 달) · 연납(연납 기한을 정했을 때) (이미 냈거나 확인 대기 중이면 제외)
 select coalesce(jsonb_agg(o order by n),'[]'::jsonb) into opts from (
  select n, jsonb_build_object('kind',k,'ym',y,'amount',a,'label',l) o from (values
   (1,'월',cur_ym,amt, mo||'월 회비'),
   (2,'월',nxt_ym,amt, case when left(nxt_ym,4)<>left(cur_ym,4) then left(nxt_ym,4)||'년 ' else '' end||split_part(nxt_ym,'-',2)::int||'월 회비'),
   (3,'연납',yr::text,_year_price(me.id, yr::text), yr||'년 연납'||case when _year_full() then ' (정상 회원가)' else '' end),
   (4,'연납',(yr+1)::text,_year_price(me.id, (yr+1)::text), (yr+1)||'년 연납'||case when _year_full() then ' (정상 회원가)' else '' end)) v(n,k,y,a,l)
  -- 연납은 총무가 연납 기한을 정했을 때만, 그 기한이 속한 해의 연납 (기한까지 할인가, 지나면 정상 회원가)
  where a > 0 and (n <> 3 or extract(year from _year_dl()) = yr) and (n <> 4 or extract(year from _year_dl()) = yr + 1)
   and not exists(select 1 from dues u where u.member_id=me.id and (u.ym = v.y or (v.k='월' and u.ym = left(v.y,4)) or (v.k='연납' and u.ym like v.y||'-%' and false)) and (u.status in ('납부','면제','연납')))
   and not exists(select 1 from dues_claims z where z.member_id=me.id and (z.ym=v.y or (v.k='월' and z.ym=left(v.y,4))) and z.status in ('대기','자동확인','확인'))) q;

 if p_action = 'info' then
  if me.role = '게스트' then return _err('게스트는 이용할 수 없습니다'); end if;
  return jsonb_build_object('year_deadline', _year_dl(), 'year_full', _year_full(), 'full_price', amt * 12, 'exempt', _due(me.id, cur_ym) = '면제대상', 'qr', cfg - 'names', 'names', case when can then cfg->'names' end, 'can', can, 'amount', amt, 'year_amount', yamt, 'ym', cur_ym, 'opts', opts,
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
  c.amount := (select (o->>'amount')::numeric from jsonb_array_elements(opts) o where o->>'kind' = c.kind and o->>'ym' = c.ym limit 1);  -- 연납은 기한 지나면 정가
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
-- 이미 지난 경기에는 알림을 보내지 않음 (설치 시점 기준)
update matches set att_noti = true where starts_at < now() - interval '2 hours' and not coalesce(att_noti,false);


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

select '설치 완료' as result;
