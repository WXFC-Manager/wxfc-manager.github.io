-- 패치: 회비 관리 시작·중지(기본 중지) · 지난 장부 표시 · 알림 앱·사이트 따로 로그인 · 탈퇴자 명단(휴지통) · 상대팀 저장·공략 메모·회원 의견(GOOD/BAD) · 구장 기억 · 연간 출석 순위 · (이전 패치 포함) 출책(미리 참석 신청) · 회원별 게스트 · 출책 마감 · 출책 알림(10분마다) · 일정/장소 변경 · 경기 취소 · 구장 위치 자동 지정
set search_path=public, extensions;
alter table attends add column if not exists guests jsonb default '[]';
alter table matches add column if not exists canceled boolean default false;
alter table matches add column if not exists lat double precision;  -- 구장 위치 (휴대폰 GPS, WGS-84)
alter table matches add column if not exists lng double precision;
alter table matches add column if not exists change_note text;
alter table matches add column if not exists changed_at timestamptz;
alter table matches add column if not exists rsvp_notify jsonb default '{"reg":true,"pre":true,"sum":true,"am":true}';
alter table matches add column if not exists rsvp_sent jsonb default '{}';

create table if not exists opponents(
 id bigint generated always as identity primary key, name text unique not null,
 memo text default '', memo_by text, memo_at timestamptz, created_at timestamptz default now());
create table if not exists opp_notes(
 id bigint generated always as identity primary key, opp_id bigint references opponents(id) on delete cascade,
 match_id bigint references matches(id) on delete set null, member_id bigint references members(id) on delete cascade,
 kind text default 'BAD', body text, created_at timestamptz default now());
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

alter table sessions add column if not exists kind text default 'web';
drop function if exists login(text, text);
create or replace function login(p_name text, p_pw text, p_kind text default 'web') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare m members; t uuid; k text := case when p_kind = 'app' then 'app' else 'web' end;
begin
 select * into m from members where name = trim(coalesce(p_name,''));
 if m.id is null then return _err('이름 또는 비밀번호가 틀립니다'); end if;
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
 if exists(select 1 from sessions where member_id = m.id and coalesce(kind,'web') = k) then
 delete from sessions where member_id = m.id and coalesce(kind,'web') = k;
 perform _notify(array[m.id], '새 기기에서 로그인됨', case when k='app' then '다른 휴대폰의 알림 앱' else '다른 브라우저(사이트)' end || '에서 로그인해 이전 기기는 자동 로그아웃되었습니다. 본인이 아니라면 바로 비밀번호를 바꾸세요', '#/me');
 end if;
 insert into sessions(member_id, kind) values(m.id, k) returning token into t;
 return jsonb_build_object('token',t);
end $$;
grant execute on function login(text,text,text) to anon, authenticated;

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

create or replace function api(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; x2 matches; adm boolean; p pays; mt meets; ok boolean; n int; xid bigint; ns text; staff boolean; vadm boolean; pid bigint; amt numeric; ids bigint[];
begin
 select m.* into me from sessions s join members m on m.id = s.member_id
 where s.token::text = p_token and m.approved and s.created_at > now() - interval '180 days';  -- 로그인 유효기간 180일
 if me.id is null then return jsonb_build_object('err','다른 기기에서 로그인했거나 로그인이 해제되었습니다. 다시 로그인해 주세요','auth',true); end if;
 staff := me.role in ('회장','부회장','총무','감독','코치');
 adm := me.role = '회장' or coalesce(me.dev, false);  -- 시스템 관리: 회장 + 개발자(최고 관리자, 회장이 바뀌어도 유지)
 vadm := adm or coalesce(me.video_admin, false);  -- 영상 관리: 회장·개발자 + 회장이 지정한 사람
 p_d := coalesce(p_d,'{}');
 perform _elect_apply();
 perform _dues_daily();
 if not exists(select 1 from config where k='rsvp_tick' and (v->>'at')::timestamptz > now() - interval '5 minutes') then
 insert into config values('rsvp_tick', jsonb_build_object('at', now())) on conflict(k) do update set v=excluded.v;
 perform _rsvp_tick();
 end if;
 if me.role = '게스트' and p_action in ('vote','nominate','electionVote','electionRevote','paySave','pollSave','meetSave','reqSave') then
 return _err('게스트는 이용할 수 없습니다 (회원 자격 복권 후 이용 가능)'); end if;

 case p_action
 when 'me' then
 return jsonb_build_object('me', to_jsonb(me)-'pw', 'unread', (select count(*) from notis where to_id=me.id and not read));

 when 'home' then
 return jsonb_build_object(
 'income', coalesce((select sum(amount) from pays where status='지급완료' and type='수입'),0),
 'spend',  coalesce((select sum(amount) from pays where status='지급완료' and type='지출'),0),
 'month_spend', coalesce((select sum(amount) from pays where status='지급완료' and type='지출'
 and date_trunc('month', paid_at at time zone 'Asia/Shanghai') = date_trunc('month', now() at time zone 'Asia/Shanghai')),0),
 'notices', coalesce((select jsonb_agg(_nrow(nt, me.id, staff) order by nt.pinned desc, nt.created_at desc) from (select * from notices
 where until is null or until >= (now() at time zone 'Asia/Shanghai')::date
 order by pinned desc, created_at desc limit 4) nt),'[]'::jsonb),
 'notice_total', (select count(*) from notices),
 'todo', coalesce((select jsonb_agg(t) from (
 select 'pay' kind, id, title, status from pays
 where (me.role='회장' and status='회장결재') or (me.role='부회장' and status='부회장결재') or (me.role='총무' and status='지급대기')
 union all
 select 'req', id, title, status from reqs where staff and status='접수'
 union all
 select 'meet', id, title, status from meets
 where (me.role='부회장' and status='부회장검토') or (me.role='회장' and status='회장결재')) t),'[]'::jsonb),
 'meets', coalesce((select jsonb_agg(t) from (select id,title,mdate from meets where status='승인'
 order by mdate desc nulls last, id desc limit 3) t),'[]'::jsonb),
 'recent', coalesce((select jsonb_agg(t) from (select id,title,amount,category,applicant from pays
 where status='지급완료' and type='지출' order by paid_at desc limit 3) t),'[]'::jsonb),
 'polls', coalesce((select jsonb_agg(t) from (select pl.id, pl.title, pl.deadline,
 exists(select 1 from votes v where v.poll_id=pl.id and v.member_id=me.id) voted
 from polls pl where not pl.closed and (pl.deadline is null or pl.deadline > now()) order by pl.id desc limit 5) t),'[]'::jsonb),
 'next', (select to_jsonb(t) from (select mt2.id, mt2.title, mt2.opponent, mt2.starts_at, mt2.venue, mt2.format, mt2.need,
 (select count(*) from attends a where a.match_id=mt2.id and a.status='참석') yes,
 (select status from attends a where a.match_id=mt2.id and a.member_id=me.id) mine
 from matches mt2 where mt2.starts_at > now() - interval '3 hours' order by mt2.starts_at limit 1) t),
 'dues_amount', coalesce((select (v->>'amount')::numeric from config where k='dues'),0),
 'mydue', _due(me.id, to_char(now() at time zone 'Asia/Shanghai','YYYY-MM')),
 'unread', (select count(*) from notis where to_id=me.id and not read));

 when 'dues' then
 ns := coalesce(nullif(p_d->>'ym',''), to_char(now() at time zone 'Asia/Shanghai','YYYY-MM'));
 return jsonb_build_object('ym', ns,
 'amount', coalesce((select (v->>'amount')::numeric from config where k='dues'),0),
 'year_amount', coalesce((select (v->>'year_amount')::numeric from config where k='dues'),0),
 'year_deadline', (select v->>'year_deadline' from config where k='dues'),
 'start_ym', (select nullif(v->>'start_ym','') from config where k='dues'),
 'club', (select v - 'daily_on' from config where k='club'),
 'risk', case when me.role in ('회장','부회장','총무') or adm then _dues_risk() end,
 'list', coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'role',m.role,
 'status', _due(m.id, ns), 'exempt', coalesce(m.dues_exempt,false), 'note', coalesce(m.dues_note,''),
 'pause', (select jsonb_build_object('id',z.id,'from',z.from_ym,'to',z.to_ym,'reason',z.reason) from dues_pause z
 where z.member_id=m.id and ns between z.from_ym and z.to_ym and not coalesce(z.guest,false) order by z.id desc limit 1),
 'amount', case when y.member_id is not null then y.amount else d.amount end,
 'at', coalesce(y.paid_at, d.paid_at), 'by', coalesce(y.by_name, d.by_name)) order by m.id)
 from members m
 left join dues d on d.member_id=m.id and d.ym=ns
 left join dues y on y.member_id=m.id and y.ym=left(ns,4) and y.status='연납'
 where m.approved and _due(m.id, ns) <> '해당없음'),'[]'::jsonb),
 'pauses', coalesce((select jsonb_agg(jsonb_build_object('id',z.id,'member_id',z.member_id,'name',m.name,'from',z.from_ym,'to',z.to_ym,
 'reason',z.reason,'by',z.by_name) order by z.from_ym) from dues_pause z join members m on m.id=z.member_id where z.to_ym >= left(ns,7) and not coalesce(z.guest,false)),'[]'::jsonb));

 when 'myDues' then
 n := coalesce(nullif(p_d->>'year','')::int, extract(year from now() at time zone 'Asia/Shanghai')::int);
 return jsonb_build_object('year', n,
 'months', (select jsonb_agg(jsonb_build_object('m', g, 'status', _due(me.id, n||'-'||lpad(g::text,2,'0'))) order by g) from generate_series(1,12) g),
 'total', coalesce((select sum(d.amount) from dues d where d.member_id=me.id and (d.ym = n::text or d.ym like n||'-%') and d.status in ('납부','연납')),0));

 when 'duesExempt' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 바꿀 수 있습니다'); end if;
 update members set dues_exempt = coalesce((p_d->>'exempt')::boolean,false), dues_note = coalesce(p_d->>'note','')
 where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'pauseSave' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 일시중단을 설정할 수 있습니다'); end if;
 if coalesce(p_d->>'from','') !~ '^\d{4}-\d{2}$' or coalesce(p_d->>'to','') !~ '^\d{4}-\d{2}$' then return _err('시작·끝 달을 입력하세요'); end if;
 if p_d->>'from' > p_d->>'to' then return _err('끝 달이 시작 달보다 빠릅니다'); end if;
 if nullif(p_d->>'pid','') is null then
 insert into dues_pause(member_id,from_ym,to_ym,reason,by_name)
 values((p_d->>'id')::bigint, p_d->>'from', p_d->>'to', coalesce(p_d->>'reason',''), me.name);
 else
 update dues_pause set from_ym=p_d->>'from', to_ym=p_d->>'to', reason=coalesce(p_d->>'reason',''), by_name=me.name
 where id=(p_d->>'pid')::bigint;
 end if;
 return jsonb_build_object('ok',true);

 when 'pauseDel' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 바꿀 수 있습니다'); end if;
 delete from dues_pause where id=(p_d->>'pid')::bigint;
 return jsonb_build_object('ok',true);

 when 'duesAmount' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 바꿀 수 있습니다'); end if;
 insert into config values('dues', jsonb_build_object(
 'amount', coalesce(nullif(p_d->>'amount','')::numeric,0),
 'year_amount', coalesce(nullif(p_d->>'year_amount','')::numeric,0),
 'year_deadline', coalesce(p_d->>'year_deadline',''),
 'start_ym', coalesce((select v->>'start_ym' from config where k='dues'), '')))
 on conflict(k) do update set v=excluded.v;
 return jsonb_build_object('ok',true);

 when 'duesActive' then
 if me.role not in ('회장','총무') and not adm then return _err('회장·총무만 바꿀 수 있습니다'); end if;
 insert into config values('dues', jsonb_build_object('start_ym', case when (p_d->>'on')::boolean then to_char(now() at time zone 'Asia/Shanghai','YYYY-MM') else '' end))
 on conflict(k) do update set v = config.v || excluded.v;
 return jsonb_build_object('ok',true);

 when 'duesSet' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 납부 체크를 할 수 있습니다'); end if;
 ns := p_d->>'ym'; xid := (p_d->>'id')::bigint;
 if ns !~ '^\d{4}-\d{2}$' or p_d->>'status' not in ('미납','납부','면제','연납') then return _err('잘못된 선택'); end if;
 if p_d->>'status' = '연납' then
 amt := coalesce((select (v->>'year_amount')::numeric from config where k='dues'), 0);
 if amt <= 0 then return _err('먼저 연납 금액을 정해 주세요'); end if;
 if exists(select 1 from dues where member_id=xid and ym=left(ns,4)) then return jsonb_build_object('ok',true); end if;
 insert into pays(type,title,category,amount,reason,status,applicant_id,applicant,history,paid_at)
 values('수입', left(ns,4)||'년 연회비(일시납) · '||(select name from members where id=xid),
 '회비', amt, '회비 납부 현황에서 자동 등록 (연납)', '지급완료', me.id, me.name, _hist(me,'연회비 납부 체크',''), now())
 returning id into pid;
 insert into dues(member_id,ym,status,amount,paid_at,by_name,pay_id) values(xid, left(ns,4), '연납', amt, now(), me.name, pid);
 return jsonb_build_object('ok',true);
 end if;
 delete from pays where id = (select pay_id from dues where member_id=xid and ym=left(ns,4));
 delete from dues where member_id=xid and ym=left(ns,4);
 amt := coalesce(nullif(p_d->>'amount','')::numeric, (select (v->>'amount')::numeric from config where k='dues'), 0);
 if p_d->>'status' = '납부' and amt <= 0 then return _err('먼저 월 회비 금액을 정해 주세요'); end if;
 delete from pays where id = (select pay_id from dues where member_id=xid and ym=ns);
 if p_d->>'status' = '미납' then
 delete from dues where member_id=xid and ym=ns;
 else
 insert into dues(member_id,ym,status,amount,paid_at,by_name,pay_id)
 values(xid, ns, p_d->>'status', case when p_d->>'status'='납부' then amt end, now(), me.name, null)
 on conflict(member_id,ym) do update set status=excluded.status, amount=excluded.amount, paid_at=now(), by_name=me.name, pay_id=null;
 if p_d->>'status' = '납부' then
 insert into pays(type,title,category,amount,reason,status,applicant_id,applicant,history,paid_at)
 values('수입', split_part(ns,'-',1)||'년 '||split_part(ns,'-',2)::int||'월 회비 · '||(select name from members where id=xid),
 '회비', amt, '회비 납부 현황에서 자동 등록', '지급완료', me.id, me.name, _hist(me,'회비 납부 체크',''), now())
 returning id into pid;
 update dues set pay_id=pid where member_id=xid and ym=ns;
 end if;
 end if;
 return jsonb_build_object('ok',true);

 when 'duesRemind' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 알림을 보낼 수 있습니다'); end if;
 ns := p_d->>'ym';
 perform _notify(array(select m.id from members m where m.approved and _due(m.id, ns) = '미납'),
 '회비 납부 안내', split_part(ns,'-',1)||'년 '||split_part(ns,'-',2)::int||'월 회비가 아직 납부되지 않았습니다', '#/dues');
 return jsonb_build_object('ok',true);

 when 'backup' then
 if not adm then return _err('회장만 백업할 수 있습니다'); end if;
 return jsonb_build_object('app','WXFC','version',1,'at',now(),
 'members', (select coalesce(jsonb_agg(to_jsonb(x) - 'pw' order by x.id),'[]'::jsonb) from members x),
 'pays',    (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from pays x),
 'meets',   (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from meets x),
 'polls',   (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from polls x),
 'votes',   (select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from votes x),
 'matches', (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from matches x),
 'attends', (select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from attends x),
 'reqs',    (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from reqs x),
 'notices', (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from notices x),
 'signups', (select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]'::jsonb) from signups x),
 'elections', (select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object('result', _eresult(x.id)) order by x.id),'[]'::jsonb) from elections x),
 'dues',    (select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from dues x),
 'dues_pause', (select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from dues_pause x),
 'videos',  (select coalesce(jsonb_agg(to_jsonb(x) - 'sign' - 'mp4' - 'link'),'[]'::jsonb) from videos x),
 'config',  (select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from config x));

 when 'matches' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(t) from (
 select x.id, x.title, x.opponent, x.starts_at, x.venue, x.format, x.need, coalesce(x.canceled,false) canceled, x.changed_at,
 x.starts_at < now() - interval '3 hours' past,
 (select count(*) from attends a where a.match_id=x.id and a.status='참석') yes,
 (select coalesce(sum(jsonb_array_length(coalesce(a.guests,'[]'))),0) from attends a where a.match_id=x.id and a.status='참석') gy,
 (select status from attends a where a.match_id=x.id and a.member_id=me.id) mine
 from matches x order by (x.starts_at < now() - interval '3 hours'), 
 case when x.starts_at >= now() - interval '3 hours' then x.starts_at end asc, x.starts_at desc limit 200) t),'[]'::jsonb),
 'venues', coalesce((select jsonb_agg(jsonb_build_object('id',v.id,'venue',v.name,'address',v.address,'map_url','') order by v.updated_at desc) from venues v),'[]'::jsonb),
 'opps', coalesce((select jsonb_agg(name order by name) from opponents),'[]'::jsonb));

 when 'match' then
 return (select jsonb_build_object(
 'm', to_jsonb(x) || jsonb_build_object('open', now() < coalesce(x.deadline, x.starts_at) and not coalesce(x.canceled,false)),
 'att', coalesce((select jsonb_agg(jsonb_build_object('id',a.member_id,'name',a.member_name,'status',a.status,'guests',coalesce(a.guests,'[]'),'photo',m.photo) order by a.at)
 from attends a left join members m on m.id=a.member_id where a.match_id=x.id),'[]'::jsonb),
 'opp', (select jsonb_build_object('id',o.id,'memo',o.memo,'memo_by',o.memo_by,'memo_at',o.memo_at,
 'games', (select count(*) from matches y where y.opponent=o.name and not coalesce(y.canceled,false) and y.starts_at < now()),
 'notes', (select count(*) from opp_notes n where n.opp_id=o.id),
 'mynote', (select count(*) from opp_notes n where n.match_id=x.id and n.member_id=me.id),
 'last', (select jsonb_build_object('body',n.body,'kind',n.kind) from opp_notes n where n.opp_id=o.id and n.kind='BAD' order by n.id desc limit 1))
 from opponents o where o.name=trim(x.opponent)),
 'mine', (select status from attends where match_id=x.id and member_id=me.id),
 'my_guests', coalesce((select guests from attends where match_id=x.id and member_id=me.id),'[]'::jsonb),
 'missing', coalesce((select jsonb_agg(m.name order by m.id) from members m where m.approved and not coalesce(m.dev,false) and m.left_at is null
 and not exists(select 1 from attends a where a.match_id=x.id and a.member_id=m.id)),'[]'::jsonb))
 from matches x where x.id=(p_d->>'id')::bigint);

 when 'matchSave' then
 if not staff then return _err('운영진만 경기를 등록할 수 있습니다'); end if;
 if coalesce(trim(p_d->>'title'),'')='' or coalesce(p_d->>'starts_at','')='' then return _err('경기 이름과 날짜·시간을 입력하세요'); end if;
 xid := nullif(p_d->>'id','')::bigint;
 if nullif(p_d->>'lat','') is not null and ((p_d->>'lat')::float8 not between -90 and 90 or (p_d->>'lng')::float8 not between -180 and 180) then return _err('위치가 올바르지 않습니다'); end if;
 if p_d ? 'rsvp_notify' and jsonb_typeof(p_d->'rsvp_notify') is distinct from 'object' then return _err('알림 설정 형식 오류'); end if;
 if trim(coalesce(p_d->>'venue','')) <> '' then insert into venues(name, address) values(left(trim(p_d->>'venue'),60), left(trim(coalesce(p_d->>'address','')),120))
 on conflict(name) do update set address=coalesce(nullif(excluded.address,''), venues.address), updated_at=now(); end if;
 if trim(coalesce(p_d->>'opponent','')) <> '' then insert into opponents(name) values(left(trim(p_d->>'opponent'),40)) on conflict(name) do nothing; end if;
 if xid is null then
 insert into matches(title,opponent,starts_at,venue,address,map_url,format,need,memo,deadline,by_id,by_name,rsvp_notify,lat,lng)
 values(trim(p_d->>'title'), left(trim(coalesce(p_d->>'opponent','')),40), (p_d->>'starts_at')::timestamptz, coalesce(p_d->>'venue',''),
 coalesce(p_d->>'address',''), coalesce(p_d->>'map_url',''), coalesce(p_d->>'format','11인제'), coalesce(nullif(p_d->>'need','')::int,11),
 coalesce(p_d->>'memo',''), nullif(p_d->>'deadline','')::timestamptz, me.id, me.name,
 coalesce(p_d->'rsvp_notify', '{"reg":true,"pre":true,"sum":true,"am":true}'), nullif(p_d->>'lat','')::float8, nullif(p_d->>'lng','')::float8) returning id into xid;
 if coalesce((p_d->'rsvp_notify'->>'reg')::boolean, true) then
 perform _notify(_ids(null), '출책해 주세요', (select title||coalesce(nullif(' vs '||opponent,' vs '),'')||' · '||to_char(starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')
 ||' · 마감 '||to_char(coalesce(deadline,starts_at) at time zone 'Asia/Shanghai','MM/DD HH24:MI') from matches where id=xid), '#/match/'||xid);
 end if;
 else
 select * into x2 from matches where id=xid;
 if x2.id is null then return _err('없는 경기입니다'); end if;
 update matches set title=trim(p_d->>'title'), opponent=left(trim(coalesce(p_d->>'opponent','')),40), starts_at=(p_d->>'starts_at')::timestamptz,
 venue=coalesce(p_d->>'venue',''), address=coalesce(p_d->>'address',''), map_url=coalesce(p_d->>'map_url',''),
 format=coalesce(p_d->>'format','11인제'), need=coalesce(nullif(p_d->>'need','')::int,11), memo=coalesce(p_d->>'memo',''),
 deadline=nullif(p_d->>'deadline','')::timestamptz, rsvp_notify=coalesce(p_d->'rsvp_notify', rsvp_notify),
 lat=nullif(p_d->>'lat','')::float8, lng=nullif(p_d->>'lng','')::float8,
 rsvp_sent = case when nullif(p_d->>'deadline','')::timestamptz is distinct from x2.deadline or (p_d->>'starts_at')::timestamptz <> x2.starts_at then '{}'::jsonb else rsvp_sent end
 where id=xid;
 ns := concat_ws(' · ',
 case when (p_d->>'starts_at')::timestamptz <> x2.starts_at then '시간 '||to_char(x2.starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI')||' → '||to_char((p_d->>'starts_at')::timestamptz at time zone 'Asia/Shanghai','MM/DD HH24:MI') end,
 case when coalesce(p_d->>'venue','') <> coalesce(x2.venue,'') then '구장 '||coalesce(nullif(x2.venue,''),'미정')||' → '||coalesce(nullif(p_d->>'venue',''),'미정') end,
 case when coalesce(p_d->>'format','') <> coalesce(x2.format,'') then x2.format||' → '||(p_d->>'format') end);
 if ns <> '' then
 if coalesce((p_d->>'reset')::boolean,false) then delete from attends where match_id=xid; end if;
 update matches set change_note = ns || coalesce(' · 사유: '||nullif(trim(p_d->>'reason'),''), '') || case when coalesce((p_d->>'reset')::boolean,false) then ' · 다시 출책해 주세요' else '' end,
 changed_at = now() where id=xid;
 perform _notify(_ids(null), case when coalesce((p_d->>'reset')::boolean,false) then '일정 변경 · 다시 출책해 주세요' else '경기 일정 변경' end,
 trim(p_d->>'title')||' · '||ns||coalesce(' · '||nullif(trim(p_d->>'reason'),''), ''), '#/match/'||xid);
 end if;
 end if;
 perform _vlink();  -- 경기를 나중에 등록해도 이미 올라온 영상이 붙도록
 return jsonb_build_object('id', xid);

 when 'videos' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(t) from (
 select v.id, v.shot_at, v.duration, v.title, v.match_id, m.title match_title, m.opponent
 from videos v left join matches m on m.id=v.match_id
 where not v.hidden and (v.sign is not null or v.mp4 is not null)
 and (nullif(p_d->>'match','') is null or v.match_id = (p_d->>'match')::bigint)
 order by v.shot_at desc nulls last limit least(coalesce(nullif(p_d->>'limit','')::int, 30), 50) offset greatest(coalesce(nullif(p_d->>'offset','')::int, 0), 0)) t),'[]'::jsonb),
 'total', (select count(*) from videos v where not v.hidden and (v.sign is not null or v.mp4 is not null)),
 'last', (select v->>'at' from config where k='video_sync_status'),
 'requested', (select v->>'at' from config where k='sync_request'));

 when 'syncRequest' then
 if not vadm then return _err('영상 관리 권한이 없습니다 (회장에게 요청하세요)'); end if;
 insert into config values('sync_request', jsonb_build_object('at', now(), 'by', me.name))
 on conflict(k) do update set v=excluded.v;
 return jsonb_build_object('ok',true);

 when 'videoPlay' then
 return (select jsonb_build_object('mp4', case when v.mp4_until > now() + interval '10 minutes' then v.mp4 end, 'link', v.link, 'shot_at', v.shot_at, 'duration', v.duration, 'title', v.title,
 'match_id', v.match_id, 'match_title', m.title, 'opponent', m.opponent, 'starts_at', m.starts_at)
 from videos v left join matches m on m.id=v.match_id where v.id=(p_d->>'id')::bigint and not v.hidden);

 when 'videoEdit' then
 if not vadm then return _err('영상 관리 권한이 없습니다 (회장에게 요청하세요)'); end if;
 update videos set title = coalesce(left(p_d->>'title',80), title),
 match_id = case when p_d ? 'match_id' then nullif(p_d->>'match_id','')::bigint else match_id end,
 link_manual = link_manual or (p_d ? 'match_id' and nullif(p_d->>'match_id','')::bigint is distinct from match_id),
 hidden = coalesce((p_d->>'hidden')::boolean, hidden)
 where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'syncKey' then
 if me.role not in ('회장','부회장') and not adm then return _err('회장·부회장만 설정할 수 있습니다'); end if;
 if coalesce(p_d->>'hash','') !~ '^[0-9a-f]{64}$' then return _err('잘못된 키'); end if;
 insert into config values('sync_key', jsonb_build_object('hash', p_d->>'hash', 'at', now(), 'by', me.name))
 on conflict(k) do update set v=excluded.v;
 return jsonb_build_object('ok',true);

 when 'matchCancel' then
 if not staff then return _err('운영진만 취소할 수 있습니다'); end if;
 update matches set canceled = coalesce((p_d->>'canceled')::boolean, true),
 change_note = case when coalesce((p_d->>'canceled')::boolean, true) then '경기 취소'||coalesce(' · 사유: '||nullif(trim(p_d->>'reason'),''),'') else '경기 재개' end, changed_at = now()
 where id=(p_d->>'id')::bigint returning title into ns;
 if ns is null then return _err('없는 경기입니다'); end if;
 perform _notify(_ids(null), case when coalesce((p_d->>'canceled')::boolean, true) then '경기가 취소되었어요' else '취소했던 경기를 다시 진행해요' end,
 ns||coalesce(' · '||nullif(trim(p_d->>'reason'),''), ''), '#/match/'||(p_d->>'id'));
 return jsonb_build_object('ok',true);

 when 'opps' then
 return coalesce((select jsonb_agg(t order by t.last desc nulls last, t.name) from (select o.id, o.name, (o.memo <> '') has_memo,
 (select count(*) from matches y where y.opponent=o.name and not coalesce(y.canceled,false) and y.starts_at < now()) games,
 (select max(y.starts_at) from matches y where y.opponent=o.name and not coalesce(y.canceled,false)) last,
 (select count(*) from opp_notes n where n.opp_id=o.id) notes from opponents o) t),'[]'::jsonb);

 when 'opp' then
 xid := (p_d->>'id')::bigint;
 return (select jsonb_build_object('id',o.id,'name',o.name,'memo',o.memo,'memo_by',o.memo_by,'memo_at',o.memo_at,
 'can_memo', adm or me.role in ('회장','감독','코치'),
 'matches', coalesce((select jsonb_agg(jsonb_build_object('id',y.id,'title',y.title,'starts_at',y.starts_at,'canceled',coalesce(y.canceled,false)) order by y.starts_at desc)
 from matches y where y.opponent=o.name),'[]'::jsonb),
 'notes', coalesce((select jsonb_agg(jsonb_build_object('id',n.id,'kind',n.kind,'body',n.body,'at',n.created_at,'name',m.name,'photo',m.photo,
 'match_at',y.starts_at,'mine',n.member_id=me.id,'del',n.member_id=me.id or staff) order by n.id desc)
 from opp_notes n left join members m on m.id=n.member_id left join matches y on y.id=n.match_id where n.opp_id=o.id),'[]'::jsonb))
 from opponents o where o.id=xid);

 when 'oppSave' then
 xid := nullif(p_d->>'id','')::bigint; ns := left(trim(coalesce(p_d->>'name','')),40);
 if p_d ? 'memo' then
 if not (adm or me.role in ('회장','감독','코치')) then return _err('공략 메모는 감독·코치·회장만 쓸 수 있습니다'); end if;
 update opponents set memo=left(coalesce(p_d->>'memo',''),2000), memo_by=me.name, memo_at=now() where id=xid;
 return jsonb_build_object('ok',true,'id',xid);
 end if;
 if not staff then return _err('운영진만 상대팀을 바꿀 수 있습니다'); end if;
 if ns = '' then return _err('팀 이름을 입력하세요'); end if;
 if exists(select 1 from opponents where name=ns and id is distinct from xid) then return _err('이미 있는 팀 이름입니다'); end if;
 if xid is null then insert into opponents(name) values(ns) returning id into xid;
 else update matches set opponent=ns where opponent=(select name from opponents where id=xid);
 update opponents set name=ns where id=xid; end if;
 return jsonb_build_object('ok',true,'id',xid);

 when 'oppDel' then
 if not staff then return _err('운영진만 삭제할 수 있습니다'); end if;
 delete from opponents where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'oppNote' then
 if coalesce(trim(p_d->>'body'),'') = '' then return _err('내용을 입력하세요'); end if;
 if coalesce(p_d->>'kind','') not in ('BAD','GOOD') then return _err('구분을 고르세요'); end if;
 xid := nullif(p_d->>'match_id','')::bigint;
 if xid is not null then
 insert into opponents(name) select trim(opponent) from matches where id=xid and trim(opponent) <> '' on conflict(name) do nothing;
 insert into opp_notes(opp_id, match_id, member_id, kind, body)
 select o.id, xid, me.id, p_d->>'kind', left(trim(p_d->>'body'),500) from matches y join opponents o on o.name=trim(y.opponent) where y.id=xid;
 else
 insert into opp_notes(opp_id, member_id, kind, body)
 select o.id, me.id, p_d->>'kind', left(trim(p_d->>'body'),500) from opponents o where o.id=(p_d->>'opp_id')::bigint;
 end if;
 if not found then return _err('상대팀을 찾을 수 없습니다'); end if;
 return jsonb_build_object('ok',true);

 when 'venueDel' then
 if not staff then return _err('운영진만 삭제할 수 있습니다'); end if;
 delete from venues where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'oppNoteDel' then
 delete from opp_notes where id=(p_d->>'id')::bigint and (member_id=me.id or staff);
 return jsonb_build_object('ok',true);

 when 'attendRank' then
 n := coalesce(nullif(p_d->>'year','')::int, extract(year from now() at time zone 'Asia/Shanghai')::int);
 return (with g as (select id, starts_at from matches where not coalesce(canceled,false) and starts_at < now()
 and extract(year from starts_at at time zone 'Asia/Shanghai') = n),
 r as (select m.id, m.name, m.photo, m.role,
 (select count(*) from g join attends a on a.match_id=g.id and a.member_id=m.id and a.status='참석') cnt,
 (select count(*) from g where g.starts_at >= date_trunc('month', m.created_at)) total
 from members m where m.approved and m.left_at is null and not coalesce(m.dev,false))
 select jsonb_build_object('year', n, 'games', (select count(*) from g),
 'years', coalesce((select jsonb_agg(distinct extract(year from starts_at at time zone 'Asia/Shanghai')::int) from matches),'[]'::jsonb),
 'list', coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'photo',photo,'role',role,'cnt',cnt,'total',total,
 'rate', case when total > 0 then round(cnt * 100.0 / total) end, 'rank', rk) order by rk, name)
 from (select r.*, rank() over (order by cnt desc) rk from r) t),'[]'::jsonb)));

 when 'rsvpRemind' then
 if not staff then return _err('운영진만 알림을 보낼 수 있습니다'); end if;
 select array_agg(m.id) into ids from members m where m.approved and m.left_at is null and not coalesce(m.dev,false)
 and not exists(select 1 from attends a where a.match_id=(p_d->>'id')::bigint and a.member_id=m.id);
 perform _notify(coalesce(ids,'{}'), '아직 출책하지 않았어요', (select title||' · '||to_char(starts_at at time zone 'Asia/Shanghai','MM/DD HH24:MI') from matches where id=(p_d->>'id')::bigint), '#/match/'||(p_d->>'id'));
 return jsonb_build_object('ok',true,'n',coalesce(cardinality(ids),0));

 when 'matchDel' then
 if not staff then return _err('운영진만 삭제할 수 있습니다'); end if;
 delete from matches where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'attend' then
 if p_d->>'status' not in ('참석','불참','미정') then return _err('잘못된 선택'); end if;
 xid := coalesce(nullif(p_d->>'mid','')::bigint, me.id);
 if xid <> me.id and not staff then return _err('운영진만 대신 고칠 수 있습니다'); end if;
 if exists(select 1 from matches where id=(p_d->>'id')::bigint and coalesce(canceled,false)) then return _err('취소된 경기입니다'); end if;
 if xid = me.id and not exists(select 1 from matches where id=(p_d->>'id')::bigint and now() < coalesce(deadline, starts_at))
 then return _err('출책이 마감되었습니다 (운영진에게 말씀해 주세요)'); end if;
 if p_d ? 'guests' and (jsonb_typeof(p_d->'guests') <> 'array' or jsonb_array_length(p_d->'guests') > 30
 or exists(select 1 from jsonb_array_elements(p_d->'guests') g where jsonb_typeof(g) <> 'string' or length(trim(g#>>'{}')) not between 1 and 20))
 then return _err('게스트 이름을 확인하세요'); end if;
 insert into attends(match_id,member_id,member_name,status,guests)
 values((p_d->>'id')::bigint, xid, (select name from members where id=xid), p_d->>'status',
 case when p_d->>'status'='참석' then coalesce(p_d->'guests','[]'::jsonb) else '[]'::jsonb end)
 on conflict(match_id,member_id) do update set status=excluded.status, member_name=excluded.member_name, at=now(),
 guests = case when excluded.status='참석' then (case when p_d ? 'guests' then excluded.guests else coalesce(attends.guests,'[]') end) else '[]'::jsonb end;
 return jsonb_build_object('ok',true);

 when 'report' then
 n := coalesce(nullif(p_d->>'year','')::int, extract(year from now() at time zone 'Asia/Shanghai')::int);
 xid := coalesce(nullif(p_d->>'month','')::int, 0);
 return (with d as (select id, type, title, category, amount, applicant, (paid_at at time zone 'Asia/Shanghai') t
 from pays where status='지급완료' and paid_at is not null),
 r as (select make_timestamp(n, greatest(xid,1)::int, 1, 0, 0, 0) s,
 case when xid > 0 then make_timestamp(n, xid::int, 1, 0, 0, 0) + interval '1 month' else make_timestamp(n+1, 1, 1, 0, 0, 0) end e)
 select jsonb_build_object('year', n, 'month', xid,
 'carry',  coalesce((select sum(case when d.type='수입' then d.amount else -d.amount end) from d, r where d.t < r.s),0),
 'income', coalesce((select sum(d.amount) from d, r where d.type='수입' and d.t >= r.s and d.t < r.e),0),
 'spend',  coalesce((select sum(d.amount) from d, r where d.type='지출' and d.t >= r.s and d.t < r.e),0),
 'cats', coalesce((select jsonb_agg(x order by x.amt desc) from (select d.category cat, sum(d.amount) amt from d, r
 where d.type='지출' and d.t >= r.s and d.t < r.e group by d.category) x),'[]'::jsonb),
 'months', (select jsonb_agg(jsonb_build_object('m', g,
 'in',  coalesce((select sum(d.amount) from d where d.type='수입' and extract(year from d.t)=n and extract(month from d.t)=g),0),
 'out', coalesce((select sum(d.amount) from d where d.type='지출' and extract(year from d.t)=n and extract(month from d.t)=g),0)) order by g)
 from generate_series(1,12) g),
 'list', coalesce((select jsonb_agg(x order by x.t) from (select d.id, d.type, d.title, d.category, d.amount, d.applicant, d.t
 from d, r where d.t >= r.s and d.t < r.e) x),'[]'::jsonb),
 'years', coalesce((select jsonb_agg(distinct extract(year from d.t)::int) from d),'[]'::jsonb)));

 when 'notiPoll' then  -- 운영진 알림 앱이 1분마다 호출 (가볍게)
 return jsonb_build_object('max', coalesce((select max(id) from notis where to_id=me.id),0),
 'list', coalesce((select jsonb_agg(t order by t.id) from (select id,title,body,link from notis
 where to_id=me.id and id > coalesce(nullif(p_d->>'after','')::bigint,0) order by id limit 20) t),'[]'::jsonb));

 when 'pays' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(t) from (
 select id,type,title,category,amount,status,applicant,created_at from pays
 where coalesce(p_d->>'status','')='' or status = p_d->>'status'
 order by created_at desc limit 300) t),'[]'::jsonb));

 when 'pay' then
 select * into p from pays where id=(p_d->>'id')::bigint;
 if p.id is null then return _err('없는 항목입니다'); end if;
 return jsonb_build_object('p', to_jsonb(p));

 when 'paySave' then
 if coalesce(p_d->>'title','')='' or coalesce((p_d->>'amount')::numeric,0) <= 0 then return _err('제목과 금액을 입력하세요'); end if;
 ok := p_d->>'type' = '수입';
 if not staff then return _err('결제안은 운영진만 올릴 수 있습니다'); end if;
 if ok and me.role not in ('회장','총무') then return _err('수입은 회장·총무만 등록할 수 있습니다'); end if;
 insert into pays(type,title,category,amount,reason,receipts,status,applicant_id,applicant,history,paid_at,skip_vice)
 values(case when ok then '수입' else '지출' end, p_d->>'title', coalesce(p_d->>'category','기타'),
 (p_d->>'amount')::numeric, coalesce(p_d->>'reason',''), coalesce(p_d->'receipts','[]'),
 case when ok then '지급완료' else '회장결재' end, me.id, me.name,
 _hist(me, case when ok then '수입 등록' else '결제안 신청' end, ''), case when ok then now() end,
 not exists(select 1 from members where approved and role='부회장'))
 returning * into p;
 if not ok then perform _notify(_ids(array['회장']), '결제안 승인 요청', me.name||': '||p.title||' ¥'||p.amount, '#/pay/'||p.id); end if;
 return jsonb_build_object('id', p.id);

 when 'payAct' then
 select * into p from pays where id=(p_d->>'id')::bigint;
 if p.id is null then return _err('없는 항목입니다'); end if;
 if p_d->>'act' in ('approve','reject') then
 ok := p_d->>'act' = 'approve';
 if p.status = '회장결재' and me.role = '회장' then
 ns := case when not ok then '반려' when p.skip_vice then '지급대기' else '부회장결재' end;
 elsif p.status = '부회장결재' and (me.role = '부회장'
 or (me.role = '회장' and not exists(select 1 from members where approved and role='부회장'))) then
 ns := case when ok then '지급대기' else '반려' end;
 else return _err('지금은 결재할 수 있는 단계가 아닙니다'); end if;
 update pays set status = ns,
 reject_reason = case when ok then '' else coalesce(p_d->>'comment','') end,
 history = history || _hist(me, case when ok then '승인' else '반려' end, p_d->>'comment') where id=p.id;
 if ns = '부회장결재' then perform _notify(_ids(array['부회장']), '결제안 승인 요청', p.title||' ¥'||p.amount, '#/pay/'||p.id);
 elsif ns = '지급대기' then
 perform _notify(_ids(array['총무']), '송금 요청', p.title||' ¥'||p.amount, '#/pay/'||p.id);
 perform _notify(array[p.applicant_id], '결제안 최종 승인', p.title, '#/pay/'||p.id);
 else perform _notify(array[p.applicant_id], '결제안 반려', p.title, '#/pay/'||p.id); end if;
 elsif p_d->>'act' = 'paid' then
 if me.role <> '총무' or p.status <> '지급대기' then return _err('총무만 승인된 건을 지급완료할 수 있습니다'); end if;
 if jsonb_array_length(coalesce(p_d->'proof','[]')) = 0 then return _err('송금 캡처를 첨부하세요'); end if;
 update pays set status='지급완료', paid_at=now(), proof=p_d->'proof', history = history || _hist(me,'지급완료','') where id=p.id;
 perform _notify(array[p.applicant_id] || _ids(array['회장']), '지급 완료', p.title||' ¥'||p.amount, '#/pay/'||p.id);
 else return _err('알 수 없는 처리'); end if;
 return jsonb_build_object('ok',true);

 when 'meets' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(t) from (
 select id,title,mdate,status,by_name,jsonb_array_length(files) nfiles,(minutes<>'') has_min from meets
 where staff or status='승인' or by_id=me.id order by mdate desc nulls last, id desc limit 300) t),'[]'::jsonb));

 when 'meet' then
 select * into mt from meets where id=(p_d->>'id')::bigint;
 if mt.id is null then return _err('없는 항목입니다'); end if;
 if not staff and mt.status <> '승인' and mt.by_id <> me.id then return _err('아직 확정되지 않은 회의입니다'); end if;
 return jsonb_build_object('m', to_jsonb(mt), 'polls', coalesce((select jsonb_agg(t) from (
 select pl.id, pl.title, pl.closed or (pl.deadline is not null and pl.deadline <= now()) closed,
 (select count(*) from votes v where v.poll_id=pl.id) n,
 exists(select 1 from votes v where v.poll_id=pl.id and v.member_id=me.id) voted
 from polls pl where pl.meet_id=mt.id order by pl.id) t),'[]'::jsonb));

 when 'pollSave' then
 if not staff then return _err('운영진만 투표를 만들 수 있습니다'); end if;
 select * into mt from meets where id=(p_d->>'meet_id')::bigint;
 if mt.status is distinct from '승인' then return _err('확정된 회의에서만 투표를 만들 수 있습니다'); end if;
 if coalesce(trim(p_d->>'title'),'')='' or jsonb_array_length(coalesce(p_d->'options','[]')) < 2 then
 return _err('투표 제목과 선택지(2개 이상)를 입력하세요'); end if;
 insert into polls(meet_id,title,options,deadline,by_id,by_name)
 values(mt.id, trim(p_d->>'title'), p_d->'options', nullif(p_d->>'deadline','')::timestamptz, me.id, me.name)
 returning id into xid;
 perform _notify(_ids(null), '투표 시작', trim(p_d->>'title'), '#/vote/'||xid);
 return jsonb_build_object('id', xid);

 when 'poll' then
 return (select jsonb_build_object(
 'p', to_jsonb(pl) || jsonb_build_object('ended', pl.closed or (pl.deadline is not null and pl.deadline <= now()),
 'meet_title', (select title from meets where id=pl.meet_id)),
 'votes', coalesce((select jsonb_agg(jsonb_build_object('name',v.member_name,'choice',v.choice,'at',v.at) order by v.at)
 from votes v where v.poll_id=pl.id),'[]'::jsonb),
 'mine', (select choice from votes where poll_id=pl.id and member_id=me.id),
 'missing', coalesce((select jsonb_agg(m.name order by m.id) from members m where m.approved and not coalesce(m.dev,false) and m.left_at is null
 and not exists(select 1 from votes v where v.poll_id=pl.id and v.member_id=m.id)),'[]'::jsonb))
 from polls pl where pl.id=(p_d->>'id')::bigint);

 when 'vote' then
 if not exists(select 1 from polls where id=(p_d->>'id')::bigint and not closed
 and (deadline is null or deadline > now())) then return _err('마감된 투표입니다'); end if;
 if (p_d->>'choice')::int < 0 or (p_d->>'choice')::int >= (select jsonb_array_length(options) from polls where id=(p_d->>'id')::bigint)
 then return _err('잘못된 선택'); end if;
 insert into votes(poll_id,member_id,member_name,choice) values((p_d->>'id')::bigint, me.id, me.name, (p_d->>'choice')::int)
 on conflict(poll_id,member_id) do update set choice=excluded.choice, member_name=excluded.member_name, at=now();
 return jsonb_build_object('ok',true);

 when 'pollClose' then
 if not staff then return _err('운영진만 마감할 수 있습니다'); end if;
 update polls set closed=true where id=(p_d->>'id')::bigint returning title into ns;
 perform _notify(_ids(null), '투표 마감', coalesce(ns,''), '#/vote/'||(p_d->>'id'));
 return jsonb_build_object('ok',true);

 when 'meetSave' then
 if not staff then return _err('회의 안건은 운영진만 올릴 수 있습니다'); end if;
 if coalesce(p_d->>'title','')='' then return _err('제목을 입력하세요'); end if;
 select count(*) into n from members where approved and role='부회장';
 insert into meets(title,mdate,agenda,files,status,skip_vice,by_id,by_name,history)
 values(p_d->>'title', nullif(p_d->>'date','')::date, coalesce(p_d->>'agenda',''), coalesce(p_d->'files','[]'),
 case when n>0 then '부회장검토' else '회장결재' end, n=0, me.id, me.name, _hist(me,'안건 상신',''))
 returning * into mt;
 perform _notify(_ids(array[case when n>0 then '부회장' else '회장' end]), '회의 안건 결재 요청', mt.title, '#/meet/'||mt.id);
 return jsonb_build_object('id', mt.id);

 when 'meetAct' then
 select * into mt from meets where id=(p_d->>'id')::bigint;
 if mt.id is null then return _err('없는 항목입니다'); end if;
 ok := p_d->>'act' = 'approve';
 if mt.status = '부회장검토' then
 if me.role <> '부회장' then return _err('부회장 결재 단계입니다'); end if;
 ns := case when ok then '회장결재' else '반려' end;
 elsif mt.status = '회장결재' then
 if me.role <> '회장' then return _err('회장 결재 단계입니다'); end if;
 ns := case when ok then '승인' else '반려' end;
 else return _err('결재할 수 없는 상태입니다'); end if;
 update meets set status=ns, history = history || _hist(me, case when ok then '승인' else '반려' end, p_d->>'comment') where id=mt.id;
 if ns='회장결재' then perform _notify(_ids(array['회장']), '회의 안건 결재 요청', mt.title, '#/meet/'||mt.id);
 elsif ns='승인' then perform _notify(_ids(null), '회의 안건 확정', mt.title, '#/meet/'||mt.id);
 else perform _notify(array[mt.by_id], '회의 안건 반려', mt.title, '#/meet/'||mt.id); end if;
 return jsonb_build_object('ok',true);

 when 'minutes' then
 if not staff then return _err('운영진만 회의록을 등록할 수 있습니다'); end if;
 select * into mt from meets where id=(p_d->>'id')::bigint;
 if mt.status is distinct from '승인' then return _err('확정된 회의에만 회의록을 등록할 수 있습니다'); end if;
 update meets set minutes=coalesce(p_d->>'minutes',''), mfiles=coalesce(p_d->'mfiles','[]') where id=mt.id;
 perform _notify(_ids(null), '회의록 등록', mt.title, '#/meet/'||mt.id);
 return jsonb_build_object('ok',true);

 when 'org' then
 return jsonb_build_object(
 'users', coalesce((select jsonb_agg(t) from (select id,name,role,position,photo,
 case when birth is not null then extract(year from age((now() at time zone 'Asia/Shanghai')::date, birth))::int end age  -- 만 나이만 공개 (생년월일은 비공개)
 from members where approved and not coalesce(dev,false) and left_at is null order by id) t),'[]'::jsonb),
 'rules', (select v from config where k='rules'),
 'club', (select v - 'daily_on' from config where k='club'));

 when 'clubSet' then
 if me.role not in ('회장','총무') and not adm then return _err('회장·총무만 바꿀 수 있습니다'); end if;
 if p_d ? 'auto_demote' and not adm then return _err('자동 강등은 회장만 켜고 끌 수 있습니다'); end if;
 if p_d ? 'guest_fee' and (coalesce(p_d->>'guest_fee','') !~ '^\d{1,5}(\.\d{1,2})?$') then return _err('참가비를 숫자로 입력하세요'); end if;
 insert into config values('club', '{"guest_fee":50,"auto_demote":false}') on conflict do nothing;
 update config set v = v
 || case when p_d ? 'guest_fee' then jsonb_build_object('guest_fee', (p_d->>'guest_fee')::numeric) else '{}'::jsonb end
 || case when p_d ? 'auto_demote' then jsonb_build_object('auto_demote', coalesce((p_d->>'auto_demote')::boolean,false), 'daily_on', '') else '{}'::jsonb end
 where k='club';
 return jsonb_build_object('ok',true);

 when 'setRules' then
 if me.role not in ('회장','총무') and not adm then return _err('회장·총무만 회칙을 등록할 수 있습니다'); end if;
 insert into config values('rules', jsonb_build_object('name',p_d->>'name','url',p_d->>'url','at',now(),'by',me.name))
 on conflict(k) do update set v=excluded.v;
 perform _notify(_ids(null), '회칙 갱신', coalesce(p_d->>'name','회칙'), '#/org');
 return jsonb_build_object('ok',true);

 when 'notices' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(_nrow(nt, me.id, staff) order by nt.pinned desc, nt.created_at desc) from notices nt),'[]'::jsonb));

 when 'noticeSave' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 공지를 쓸 수 있습니다'); end if;
 if coalesce(trim(p_d->>'title'),'') = '' then return _err('제목을 입력하세요'); end if;
 xid := nullif(p_d->>'id','')::bigint;
 if xid is null then
 insert into notices(title, body, pinned, until, by_name, kind, memo_label, signup_until)
 values(left(trim(p_d->>'title'),100), left(coalesce(p_d->>'body',''),5000), coalesce((p_d->>'pinned')::boolean,false), nullif(p_d->>'until','')::date, me.name,
 case when coalesce((p_d->>'signup')::boolean,false) or p_d->>'survey' = 'size' then 'signup' else 'notice' end,
 nullif(left(trim(coalesce(p_d->>'memo_label','')),30),''), nullif(p_d->>'signup_until','')::timestamptz)
 returning id into xid;
 update notices set survey = case when p_d->>'survey' = 'size' then 'size' end where id = xid;
 else
 update notices set title=left(trim(p_d->>'title'),100), body=left(coalesce(p_d->>'body',''),5000), pinned=coalesce((p_d->>'pinned')::boolean,false),
 until=nullif(p_d->>'until','')::date, updated_at=now(),
 memo_label=case when kind='signup' then nullif(left(trim(coalesce(p_d->>'memo_label','')),30),'') else memo_label end,
 signup_until=case when kind='signup' then nullif(p_d->>'signup_until','')::timestamptz else signup_until end
 where id=xid;
 end if;
 if coalesce((p_d->>'notify')::boolean,false) then perform _notify(_ids(null), '📢 공지', left(trim(p_d->>'title'),100), '#/notice/'||xid); end if;
 return jsonb_build_object('ok',true,'id',xid);

 when 'noticeDel' then
 if me.role not in ('회장','총무') then return _err('회장·총무만 공지를 지울 수 있습니다'); end if;
 delete from elections where id=(select election_id from notices where id=(p_d->>'id')::bigint);
 delete from notices where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'notice' then
 return jsonb_build_object('n', (select _nrow(nt, me.id, staff) from notices nt where nt.id=(p_d->>'id')::bigint),
 'my', (select to_jsonb(s) from signups s where s.notice_id=(p_d->>'id')::bigint and s.member_id=me.id));

 when 'signup' then
 if not exists(select 1 from notices nt where nt.id=(p_d->>'id')::bigint and nt.kind='signup' and not coalesce(nt.closed,false)
 and (nt.signup_until is null or nt.signup_until > now())) then return _err('신청이 마감되었습니다'); end if;
 if (select survey from notices where id=(p_d->>'id')::bigint) = 'size' then
 if not _size_ok(coalesce(p_d->>'size','')) or not _size_ok(coalesce(p_d->>'size_bot','')) then return _err('상의·하의 사이즈를 고르세요'); end if;
 if nullif(p_d->>'back_no','') is not null and p_d->>'back_no' !~ '^\d{1,3}$' then return _err('등번호는 숫자 3자리까지'); end if;
 insert into signups(notice_id, member_id, name, memo, size, size_bot, back_no)
 values((p_d->>'id')::bigint, me.id, me.name, '', p_d->>'size', p_d->>'size_bot', nullif(p_d->>'back_no',''))
 on conflict (notice_id, member_id) where member_id is not null do update set size=excluded.size, size_bot=excluded.size_bot, back_no=excluded.back_no;
 if coalesce((p_d->>'update_profile')::boolean,false) then
 update members set size=p_d->>'size', size_bot=p_d->>'size_bot', back_no=nullif(p_d->>'back_no','') where id=me.id;
 end if;
 return jsonb_build_object('ok',true);
 end if;
 insert into signups(notice_id, member_id, name, memo) values((p_d->>'id')::bigint, me.id, me.name, left(coalesce(p_d->>'memo',''),50))
 on conflict (notice_id, member_id) where member_id is not null do update set memo=excluded.memo;
 return jsonb_build_object('ok',true);

 when 'signupCancel' then
 if not exists(select 1 from notices nt where nt.id=(p_d->>'id')::bigint and not coalesce(nt.closed,false)
 and (nt.signup_until is null or nt.signup_until > now())) then return _err('마감된 신청은 취소할 수 없습니다'); end if;
 delete from signups where notice_id=(p_d->>'id')::bigint and member_id=me.id;
 return jsonb_build_object('ok',true);

 when 'signupList' then
 if not staff then return _err('운영진만 볼 수 있습니다'); end if;
 return jsonb_build_object('n', (select _nrow(nt, me.id, staff) from notices nt where nt.id=(p_d->>'id')::bigint),
 'list', coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'memo',s.memo,'photo',m.photo,'proxy',s.member_id is null,'at',s.created_at,
 'size',s.size,'size_bot',s.size_bot,'back_no',s.back_no,'base',m.size,'base_bot',m.size_bot) order by s.created_at, s.id)
 from signups s left join members m on m.id=s.member_id where s.notice_id=(p_d->>'id')::bigint),'[]'::jsonb),
 'missing', coalesce((select jsonb_agg(m.name order by m.name) from members m where m.approved and m.left_at is null and not coalesce(m.dev,false)
 and not exists(select 1 from signups s where s.notice_id=(p_d->>'id')::bigint and s.member_id=m.id)),'[]'::jsonb));

 when 'signupRemind' then
 if not staff then return _err('운영진만 알림을 보낼 수 있습니다'); end if;
 select array_agg(m.id) into ids from members m where m.approved and m.left_at is null and not coalesce(m.dev,false)
 and not exists(select 1 from signups s where s.notice_id=(p_d->>'id')::bigint and s.member_id=m.id);
 perform _notify(coalesce(ids,'{}'), '아직 응답하지 않았어요', (select title from notices where id=(p_d->>'id')::bigint), '#/notice/'||(p_d->>'id'));
 return jsonb_build_object('ok',true,'n',coalesce(cardinality(ids),0));

 when 'setProfile' then
 if nullif(p_d->>'back_no','') is not null and p_d->>'back_no' !~ '^\d{1,3}$' then return _err('등번호는 숫자 3자리까지'); end if;
 if nullif(p_d->>'size','') is not null and not _size_ok(p_d->>'size') or nullif(p_d->>'size_bot','') is not null and not _size_ok(p_d->>'size_bot') then return _err('사이즈를 다시 고르세요'); end if;
 update members set back_no=nullif(p_d->>'back_no',''), size=nullif(p_d->>'size',''), size_bot=nullif(p_d->>'size_bot','') where id=me.id;
 return jsonb_build_object('ok',true,'taken_by',(select string_agg(name, ', ') from members where back_no=nullif(p_d->>'back_no','') and id<>me.id
 and approved and left_at is null and not coalesce(dev,false)));

 when 'signupAdd' then
 if not staff then return _err('운영진만 대리 등록할 수 있습니다'); end if;
 if coalesce(trim(p_d->>'name'),'') = '' then return _err('이름을 입력하세요'); end if;
 insert into signups(notice_id, name, memo, by_name) values((p_d->>'id')::bigint, left(trim(p_d->>'name'),30), left(coalesce(p_d->>'memo',''),50), me.name);
 return jsonb_build_object('ok',true);

 when 'signupDel' then
 if not staff then return _err('운영진만 지울 수 있습니다'); end if;
 delete from signups where id=(p_d->>'sid')::bigint;
 return jsonb_build_object('ok',true);

 when 'signupClose' then
 if not staff then return _err('운영진만 마감할 수 있습니다'); end if;
 update notices set closed=coalesce((p_d->>'closed')::boolean,true) where id=(p_d->>'id')::bigint and kind='signup';
 return jsonb_build_object('ok',true);

 when 'electionNew' then
 if me.role <> '회장' then return _err('회장만 선거를 시작할 수 있습니다'); end if;
 if nullif(p_d->>'rec_until','') is null then return _err('추천 마감을 정하세요'); end if;
 insert into elections(title, rec_until, apply_on)
 values(coalesce(nullif(trim(p_d->>'title'),''), extract(year from now() at time zone 'Asia/Shanghai')::int + 1 || '년 임원 선거'),
 (p_d->>'rec_until')::timestamptz,
 coalesce(nullif(p_d->>'apply_on','')::date, make_date(extract(year from now() at time zone 'Asia/Shanghai')::int + 1, 1, 1)))
 returning id into xid;
 insert into notices(title, body, pinned, by_name, kind, election_id)
 values((select title from elections where id=xid),
 coalesce(nullif(trim(p_d->>'body'),''), '회장 · 부회장 · 감독 후보를 추천해 주세요. 본인을 고르면 출마입니다. 추천 내용은 회장만 봅니다.'),
 true, me.name, 'election', xid) returning id into pid;
 perform _notify(_ids(null), '🗳 임원 선거', '후보 추천이 시작됐어요', '#/election/'||xid);
 return jsonb_build_object('ok',true,'id',xid);

 when 'election' then
 return (select jsonb_build_object(
 'e', to_jsonb(e) || jsonb_build_object('phase', _ephase(e)),
 'notice', (select jsonb_build_object('id',n.id,'body',n.body) from notices n where n.election_id=e.id limit 1),
 'members', coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'photo',m.photo,'role',m.role) order by m.name) from members m where m.approved and not coalesce(m.dev,false) and m.left_at is null),'[]'::jsonb),
 'mine', coalesce((select jsonb_object_agg(x.position, x.candidate_id) from nominations x where x.election_id=e.id and x.member_id=me.id),'{}'::jsonb),
 'mine_reason', (select x.reason from nominations x where x.election_id=e.id and x.member_id=me.id limit 1),
 'mine_named', (select bool_or(x.named) from nominations x where x.election_id=e.id and x.member_id=me.id),
 'noms', case when me.role='회장' then coalesce((select jsonb_agg(t) from (
 select x.position, x.candidate_id, m.name, m.photo, count(*) cnt, bool_or(x.member_id = x.candidate_id) self,
 jsonb_agg(jsonb_build_object('reason',x.reason,'by',case when x.named then r.name end,'self',x.member_id=x.candidate_id) order by x.created_at) letters
 from nominations x join members m on m.id=x.candidate_id join members r on r.id=x.member_id
 where x.election_id=e.id group by x.position, x.candidate_id, m.name, m.photo order by x.position, count(*) desc) t),'[]'::jsonb) end,
 'cands', coalesce((select jsonb_agg(jsonb_build_object('position',c.position,'id',c.candidate_id,'name',m.name,'photo',m.photo) order by c.position, m.name)
 from candidates c join members m on m.id=c.candidate_id where c.election_id=e.id and c.round=e.round),'[]'::jsonb),
 'voted', exists(select 1 from voted v where v.election_id=e.id and v.round=e.round and v.member_id=me.id),
 'turnout', (select count(*) from voted v where v.election_id=e.id and v.round=e.round),
 'total', (select count(*) from members where approved and not coalesce(dev,false) and left_at is null),
 'result', case when _ephase(e)='result' and e.round > 0 then _eresult(e.id) end)
 from elections e where e.id=(p_d->>'id')::bigint);

 when 'nominate' then
 select * into ok from (select _ephase(e)='rec' from elections e where e.id=(p_d->>'id')::bigint) t;
 if not coalesce(ok,false) then return _err('추천 기간이 아닙니다'); end if;
 delete from nominations where election_id=(p_d->>'id')::bigint and member_id=me.id;
 insert into nominations(election_id, member_id, position, candidate_id, reason, named)
 select (p_d->>'id')::bigint, me.id, k, v::bigint, left(coalesce(p_d->>'reason',''),300), coalesce((p_d->>'named')::boolean,false)
 from jsonb_each_text(coalesce(p_d->'picks','{}'::jsonb)) as j(k, v)
 where v ~ '^\d+$' and k in ('회장','부회장','감독') and exists(select 1 from members m where m.id=v::bigint and m.approved);
 return jsonb_build_object('ok',true);

 when 'electionStart' then
 if me.role <> '회장' then return _err('회장만 투표를 시작할 수 있습니다'); end if;
 xid := (p_d->>'id')::bigint;
 if (select _ephase(e) from elections e where e.id=xid) not in ('rec','confirm') then return _err('이미 투표가 시작되었습니다'); end if;
 if nullif(p_d->>'vote_until','') is null or (p_d->>'vote_until')::timestamptz <= now() then return _err('투표 마감을 정하세요'); end if;
 update elections set round=1 where id=xid;
 insert into candidates(election_id, round, position, candidate_id)
 select xid, 1, k, v::bigint from jsonb_each(coalesce(p_d->'include','{}'::jsonb)) as j(k, arr), jsonb_array_elements_text(arr) as v
 where k in ('회장','부회장','감독') and v ~ '^\d+$' on conflict do nothing;
 if not exists(select 1 from candidates where election_id=xid and round=1) then return _err('후보가 한 명도 없습니다'); end if;
 insert into tallies(election_id, round, position, choice)
 select xid, 1, position, candidate_id::text from candidates where election_id=xid and round=1
 union select xid, 1, position, 'abstain' from candidates where election_id=xid and round=1
 union select xid, 1, position, 'no' from candidates where election_id=xid and round=1 group by position having count(*)=1
 on conflict do nothing;
 update elections set phase='vote', vote_until=(p_d->>'vote_until')::timestamptz where id=xid;
 perform _notify(_ids(null), '🗳 임원 선거', '익명 투표가 시작됐어요', '#/election/'||xid);
 return jsonb_build_object('ok',true);

 when 'electionVote' then
 xid := (p_d->>'id')::bigint;
 select round into pid from elections e where e.id=xid and _ephase(e)='vote';
 if pid is null then return _err('투표 기간이 아닙니다'); end if;
 if exists(select 1 from voted where election_id=xid and round=pid and member_id=me.id) then return _err('이미 투표했습니다'); end if;
 if exists(select 1 from (select distinct position from candidates where election_id=xid and round=pid) c
 where not exists(select 1 from tallies t where t.election_id=xid and t.round=pid and t.position=c.position and t.choice = p_d->'picks'->>c.position))
 then return _err('모든 직책을 골라 주세요'); end if;
 insert into voted values(xid, pid, me.id);
 update tallies t set n = t.n + 1 where t.election_id=xid and t.round=pid and t.choice = p_d->'picks'->>t.position;
 return jsonb_build_object('ok',true);

 when 'electionRevote' then
 if me.role <> '회장' then return _err('회장만 재투표를 시작할 수 있습니다'); end if;
 xid := (p_d->>'id')::bigint;
 if (select _ephase(e) from elections e where e.id=xid) <> 'result' then return _err('투표가 끝난 뒤에 할 수 있습니다'); end if;
 if nullif(p_d->>'vote_until','') is null or (p_d->>'vote_until')::timestamptz <= now() then return _err('재투표 마감을 정하세요'); end if;
 select round + 1 into n from elections where id=xid;
 insert into candidates(election_id, round, position, candidate_id)
 select xid, n, r->>'position', (c->>'choice')::bigint
 from jsonb_array_elements(_eresult(xid)) r, jsonb_array_elements(r->'rows') c
 where r->>'status'='tie' and c->>'choice' ~ '^\d+$'
 and (c->>'n')::int = (select max((c2->>'n')::int) from jsonb_array_elements(r->'rows') c2 where c2->>'choice' ~ '^\d+$');
 if not exists(select 1 from candidates where election_id=xid and round=n) then return _err('동점인 직책이 없습니다'); end if;
 insert into tallies(election_id, round, position, choice)
 select xid, n, position, candidate_id::text from candidates where election_id=xid and round=n
 union select xid, n, position, 'abstain' from candidates where election_id=xid and round=n
 on conflict do nothing;
 update elections set phase='vote', round=n, vote_until=(p_d->>'vote_until')::timestamptz where id=xid;
 perform _notify(_ids(null), '🗳 재투표', '동점이라 다시 투표해요', '#/election/'||xid);
 return jsonb_build_object('ok',true);

 when 'coachSet' then
 if me.role not in ('감독','회장') then return _err('감독만 코치를 지정할 수 있습니다'); end if;
 xid := (p_d->>'id')::bigint;
 if (select role from members where id=xid) not in ('회원','코치') then return _err('회원·코치만 바꿀 수 있습니다'); end if;
 update members set role = case when coalesce((p_d->>'on')::boolean,false) then '코치' else '회원' end where id=xid;
 if coalesce((p_d->>'on')::boolean,false) then perform _notify(array[xid], '역할 변경', '코치로 지정되었습니다', '#/me'); end if;
 return jsonb_build_object('ok',true);

 when 'setBirth' then
 if nullif(p_d->>'birth','') is not null and ((p_d->>'birth') !~ '^\d{4}-\d{2}-\d{2}$' or (p_d->>'birth')::date < date '1930-01-01' or (p_d->>'birth')::date > current_date) then
 return _err('생년월일을 다시 확인하세요'); end if;
 update members set birth=nullif(p_d->>'birth','')::date where id=me.id;
 return jsonb_build_object('ok',true);

 when 'setPhoto' then
 if not _photo_ok(nullif(p_d->>'url','')) then return _err('사진 주소가 올바르지 않습니다'); end if;
 update members set photo=nullif(p_d->>'url','') where id=me.id;
 return jsonb_build_object('ok',true);

 when 'setNote' then
 if not adm then return _err('회장만 수정할 수 있습니다'); end if;
 insert into config values('admin_note', jsonb_build_object('text',coalesce(p_d->>'text','')))
 on conflict(k) do update set v=excluded.v;
 return jsonb_build_object('ok',true);

 when 'mePage' then
 return jsonb_build_object(
 'notis', coalesce((select jsonb_agg(t) from (select id,title,body,link,read,created_at from notis
 where to_id=me.id order by created_at desc limit 50) t),'[]'::jsonb),
 'users', case when adm then coalesce((select jsonb_agg(t) from (
 select id,name,role,position,approved,coalesce(video_admin,false) video_admin,photo,coalesce(dev,false) dev,birth,left_at,back_no,size,size_bot,coalesce(pw_reset,false) pw_reset from members order by approved, id) t),'[]'::jsonb) else '[]'::jsonb end,
 'note', case when adm then (select v->>'text' from config where k='admin_note') end,
 'sync', case when me.role in ('회장','부회장') or adm then jsonb_build_object('key_at', (select v->>'at' from config where k='sync_key'),
 'status', (select v from config where k='video_sync_status'), 'count', (select count(*) from videos where sign is not null)) end,
 'storage', case when adm then (select coalesce(sum((o.metadata->>'size')::bigint),0) from storage.objects o where o.bucket_id='files') end);

 when 'readAll' then
 update notis set read=true where to_id=me.id and not read;
 return jsonb_build_object('ok',true);

 when 'setUser' then
 if not adm then return _err('회장만 회원을 관리할 수 있습니다'); end if;
 xid := (p_d->>'id')::bigint;
 if not coalesce(me.dev,false) and coalesce((select dev from members where id=xid),false) then return _err('개발자(최고 관리자) 계정은 바꿀 수 없습니다'); end if;
 if p_d ? 'approved' then
 update members set approved=true where id=xid;
 perform _notify(array[xid], '가입 승인', '축구회 가입이 승인되었습니다', '#/');
 end if;
 if p_d ? 'position' then update members set position=coalesce(p_d->>'position','') where id=xid; end if;
 if p_d ? 'video_admin' then
 update members set video_admin=coalesce((p_d->>'video_admin')::boolean,false) where id=xid;
 if coalesce((p_d->>'video_admin')::boolean,false) then
 perform _notify(array[xid], '영상 관리 권한', '경기 영상 가져오기·정리 권한이 생겼습니다', '#/videos');
 end if;
 end if;
 if p_d ? 'role' then
 if xid = me.id then return _err('본인 역할은 회장 인계로만 바꿀 수 있습니다'); end if;
 if p_d->>'role' not in ('회장','부회장','총무','감독','코치','회원','게스트') then return _err('잘못된 역할'); end if;
 select role into ns from members where id=xid;
 update members set role=p_d->>'role' where id=xid;
 if p_d->>'role' = '게스트' and ns <> '게스트' then
 insert into dues_pause(member_id, from_ym, to_ym, reason, by_name, guest)
 values(xid, to_char((now() at time zone 'Asia/Shanghai') + interval '1 month','YYYY-MM'), '9999-12', '게스트', me.name, true);
 elsif ns = '게스트' and p_d->>'role' <> '게스트' then
 update dues_pause set to_ym = to_char(now() at time zone 'Asia/Shanghai','YYYY-MM') where member_id=xid and guest and to_ym='9999-12';
 delete from dues_pause where member_id=xid and guest and from_ym > to_ym;
 end if;
 if p_d->>'role' = '회장' then update members set role='회원' where role='회장' and id <> xid; end if;  -- 회장은 한 명: 기존 회장은 회원으로
 perform _notify(array[xid], '역할 변경', (p_d->>'role')||'(으)로 지정되었습니다', '#/me');
 end if;
 if p_d ? 'pw' then
 if length(coalesce(p_d->>'pw','')) < 4 then return _err('비밀번호는 4자 이상'); end if;
 update members set pw=crypt(p_d->>'pw', gen_salt('bf')), pw_reset=true where id=xid;
 delete from sessions where member_id=xid;
 end if;
 return jsonb_build_object('ok',true);

 when 'leaveUser', 'restoreUser' then
 if not adm then return _err('회장만 할 수 있습니다'); end if;
 xid := (p_d->>'id')::bigint;
 if coalesce((select dev from members where id=xid),false) then return _err('개발자(최고 관리자) 계정은 바꿀 수 없습니다'); end if;
 if xid = me.id then return _err('본인은 탈퇴 처리할 수 없습니다'); end if;
 if p_action = 'leaveUser' then
 if (select role from members where id=xid) = '회장' then return _err('회장은 탈퇴 처리할 수 없습니다 (먼저 회장 인계)'); end if;
 update members set left_at=current_date, role=case when role in ('부회장','총무','감독','코치') then '회원' else role end, video_admin=false where id=xid;
 delete from sessions where member_id=xid;
 else update members set left_at=null where id=xid; end if;
 return jsonb_build_object('ok',true);

 when 'delUser' then
 if not adm then return _err('회장만 삭제할 수 있습니다'); end if;
 if coalesce((select dev from members where id=(p_d->>'id')::bigint),false) then return _err('개발자(최고 관리자) 계정은 삭제할 수 없습니다'); end if;
 if (p_d->>'id')::bigint = me.id then return _err('본인은 삭제할 수 없습니다'); end if;
 if exists(select 1 from members where id=(p_d->>'id')::bigint and approved and left_at is null) then return _err('먼저 탈퇴 처리한 뒤 탈퇴자 명단에서 완전 삭제하세요'); end if;
 delete from members where id=(p_d->>'id')::bigint;
 return jsonb_build_object('ok',true);

 when 'setPw' then
 if me.pw <> crypt(coalesce(p_d->>'old',''), me.pw) then return _err('현재 비밀번호가 틀립니다'); end if;
 if length(coalesce(p_d->>'new','')) < 4 then return _err('새 비밀번호는 4자 이상'); end if;
 update members set pw=crypt(p_d->>'new', gen_salt('bf')), pw_reset=false where id=me.id;
 return jsonb_build_object('ok',true);

 when 'setPwFirst' then  -- 초기 비밀번호(관리자가 정한 비밀번호)로 들어온 첫 로그인 때만: 현재 비밀번호 없이 변경
 if not coalesce(me.pw_reset,false) then return _err('비밀번호 변경 메뉴를 이용하세요'); end if;
 if length(coalesce(p_d->>'new','')) < 4 then return _err('새 비밀번호는 4자 이상'); end if;
 if p_d->>'new' = '1234' then return _err('초기 비밀번호(1234)와 다른 비밀번호로 바꿔 주세요'); end if;
 update members set pw=crypt(p_d->>'new', gen_salt('bf')), pw_reset=false where id=me.id;
 return jsonb_build_object('ok',true);

 when 'reqs' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(t) from (
 select id,by_name,title,body,status,reply,replied_by,created_at,updated_at from reqs order by id desc limit 300) t),'[]'::jsonb));

 when 'reqSave' then
 if coalesce(trim(p_d->>'title'),'')='' then return _err('제목을 입력하세요'); end if;
 insert into reqs(by_id,by_name,title,body) values(me.id, me.name, trim(p_d->>'title'), coalesce(p_d->>'body',''))
 returning id into xid;
 perform _notify(_ids(array['회장','부회장','총무','감독','코치']), '회원 요청사항', me.name||': '||trim(p_d->>'title'), '#/req/'||xid);
 return jsonb_build_object('id', xid);

 when 'reqReply' then
 if not staff then return _err('운영진만 답변할 수 있습니다'); end if;
 update reqs set status = coalesce(nullif(p_d->>'status',''), status),
 reply = coalesce(p_d->>'reply', reply), replied_by = me.name, updated_at = now()
 where id = (p_d->>'id')::bigint returning by_id into xid;
 if xid is null then return _err('없는 항목입니다'); end if;
 perform _notify(array[xid], '요청사항 답변 ('||coalesce(p_d->>'status','')||')', coalesce(left(p_d->>'reply',30),''), '#/req/'||(p_d->>'id'));
 return jsonb_build_object('ok',true);

 when 'export' then
 return jsonb_build_object('list', coalesce((select jsonb_agg(t) from (
 select id,type,title,category,amount,status,applicant,reason,created_at,paid_at from pays order by id) t),'[]'::jsonb));

 when 'logout' then
 delete from sessions where token::text = p_token;
 return jsonb_build_object('ok',true);

 else return _err('알 수 없는 요청');
 end case;
end $$;
grant execute on function api(text,text,jsonb) to anon, authenticated;
select '설치 완료' || case when exists(select 1 from pg_extension where extname='pg_cron') then ' · 출책 알림 10분마다 자동 실행 예약됨' else ' · 자동 실행 예약 안 됨(접속 때 처리)' end as result;
