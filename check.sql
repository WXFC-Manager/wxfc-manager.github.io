-- WKFC 서버 점검: 실행하면 기능별로 설치 여부(✅/❌)와 설정 상태가 표로 나옵니다. 아무것도 바꾸지 않습니다.
with f(item, ok) as (values
 ('평일 운동 (meetups)',                to_regprocedure('public.meetups(text,text,jsonb)') is not null),
 ('평일 운동 2시간 전 알림 예약',        case when to_regclass('cron.job') is null then false else (xpath('/row/c/text()', query_to_xml('select count(*) c from cron.job where jobname=''wkfc-meetup''', false, true, '')))[1]::text::int > 0 end),
 ('구장 사용권 (vc)',                    to_regprocedure('public.vc(text,text,jsonb)') is not null),
 ('카풀 대기 자동 탑승 (_ride_fill)',    to_regprocedure('public._ride_fill(bigint)') is not null),
 ('카풀 좌석 계산 (게스트 포함)',        to_regprocedure('public._ride_used(bigint)') is not null),
 ('게스트 카풀 칸 (guest_regs.ride_id)', exists(select 1 from information_schema.columns where table_name='guest_regs' and column_name='ride_id')),
 ('게스트 신청 링크 (guest_pub)',        to_regprocedure('public.guest_pub(text,jsonb)') is not null),
 ('회비 QR 송금 (duespay)',              to_regprocedure('public.duespay(text,text,jsonb)') is not null),
 ('신입 추천인 (refs)',                  to_regprocedure('public.refs(text,text,jsonb)') is not null),
 ('추천인 가입 (register 8칸)',          to_regprocedure('public.register(text,text,text,text,text,text,text,text)') is not null),
 ('연말 시상·MVP (awards)',              to_regprocedure('public.awards(text,text,jsonb)') is not null),
 ('결산 발행 결재 (settle)',             to_regprocedure('public.settle(text,text,jsonb)') is not null),
 ('抖音 쇼츠 정리됨 (없어야 정상)',      to_regprocedure('public.shorts(text,text,jsonb)') is null and to_regclass('public.shorts') is null)
), s(item, ok, note) as (values
 ('회비 금액 설정',      coalesce((select (v->>'amount')::numeric from config where k='dues'),0) > 0, '월 '||coalesce((select v->>'amount' from config where k='dues'),'-')||' · 연납 '||coalesce((select v->>'year_amount' from config where k='dues'),'-')),
 ('회비 QR 등록',        (select coalesce(v->>'alipay', v->>'wechat') from config where k='payqr') is not null, coalesce((select case when v->>'alipay' is not null then '支付宝 ✓ ' else '' end || case when v->>'wechat' is not null then '위챗 ✓' else '' end from config where k='payqr'),'아직 없음 → 회비 화면에서 등록')),
 ('QR 받는 사람 이름',   jsonb_array_length(coalesce((select v->'names' from config where k='payqr'),'[]')) > 0, coalesce((select (v->'names')::text from config where k='payqr'),'아직 없음 → BYEONGJIN 입력')),
 ('감사 지정',           exists(select 1 from members where auditor and approved and left_at is null), coalesce((select name from members where auditor and approved and left_at is null limit 1),'아직 없음 → 결산 화면 맨 아래에서 지정')),
 ('구장 사용권 등록',    exists(select 1 from venue_packs), (select count(*)||'건' from venue_packs))
)
select '기능' as 구분, item as 항목, case when ok then '✅' else '❌' end as 상태, '' as 비고 from f
union all
select '설정', item, case when ok then '✅' else '⚠️' end, note from s;
