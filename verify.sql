-- 패치 적용 확인 (조회만 함 · 아무것도 바꾸지 않음) — 12/29 patch.sql · patch2.sql · patch3.sql
with f as (select p.proname, p.prosrc, has_function_privilege('anon', p.oid, 'execute') pub
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'),
chk(no, 항목, ok) as (values
 (1,  '로그인 기기 3개 유지',                 exists(select 1 from f where proname='login' and prosrc like '%lim int%')),
 (2,  '비밀번호 바꾸면 다른 기기 로그아웃',      exists(select 1 from pg_trigger where tgname='pw_logout')),
 (3,  '결제 라인 부회장→총무→회장',            exists(select 1 from f where proname='_pay_route' and prosrc like '%총무%')),
 (4,  '결재 처리 함수 (payok)',                exists(select 1 from f where proname='payok' and pub)),
 (5,  'root 모든 권한 (api)',                  exists(select 1 from f where proname='api' and prosrc like '%god := coalesce(me.dev%')),
 (6,  'root 결재 기록 (payok)',                exists(select 1 from f where proname='payok' and prosrc like '%me.role := need%')),
 (7,  'root 카풀 게스트 연락처 (ride)',         exists(select 1 from f where proname='ride' and prosrc like '%or coalesce(me.dev,false)%' and pub)),
 (8,  '회원 관리 권한 분리 (mem)',             exists(select 1 from f where proname='mem' and pub)),
 (9,  '장기 게스트 가입 (register)',           exists(select 1 from f where proname='register' and prosrc like '%p_guest%' and pub)),
 (10, '게스트 전환 정리 트리거',               exists(select 1 from pg_trigger where tgname='guest_switch')),
 (11, '공지 투표 (npoll)',                     exists(select 1 from f where proname='npoll' and pub) and to_regclass('public.npvotes') is not null),
 (12, '투표 마감 알림 예약',                   exists(select 1 from f where proname='_npoll_tick')),
 (13, '회비 탭 · 연납 기한 (duespay)',          exists(select 1 from f where proname='duespay' and prosrc like '%_year_dl()%' and pub)),
 (14, '연납 정상 회원가 계산',                 exists(select 1 from f where proname='_year_price')),
 (15, '총무 회비 면제',                        exists(select 1 from f where proname='_due' and prosrc like '%role = ''총무''%')),
 (16, '경기 후 출석 확인·노쇼 (noshow)',        exists(select 1 from f where proname='noshow' and pub) and exists(select 1 from information_schema.columns where table_name='matches' and column_name='att_checked_at')),
 (17, '출석 확인 알림 예약',                   exists(select 1 from f where proname='_attcheck_tick')),
 (18, '구장 관리 (venue)',                     exists(select 1 from f where proname='venue' and pub)),
 (19, '평일 운동 중복 등록 방지',               exists(select 1 from f where proname='meetups' and prosrc like '%두 번 눌림 방지%')),
 (20, '정식 경기 중복 등록 방지',               exists(select 1 from f where proname='api' and prosrc like '%방금 한 번 더 누른 경우%')),
 (21, '화면용 함수 권한 (장부·총무 업무·카풀)', (select bool_and(pub) from f where proname in ('ledger','ops','ride','leaving','back_taken')))
)
select no as 번호, 항목, case when ok then '✅' else '❌' end as 결과 from chk order by 1;
