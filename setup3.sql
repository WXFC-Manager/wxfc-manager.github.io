-- WKFC 설치 3/3: setup.sql → setup2.sql 다음에 실행 (결산 결재 · 게스트 링크 · 연말 시상 · 추천인 · 평일 운동 · 구장 사용권 · 회비 QR 송금)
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
-- 신입 추천인: 가입 신청 때 추천인(회원 실명) 입력 → 승인되면 추천인·총무에게 알림 → 총무 업무 화면에서 추천 보상 지급 체크
alter table members add column if not exists referrer_id bigint references members(id) on delete set null;
alter table members add column if not exists ref_paid_at timestamptz;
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
select '3/3 설치 완료' as result;
