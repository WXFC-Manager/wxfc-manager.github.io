-- 정식 운영 전 초기화: 테스트 기록을 모두 지우고 개발자(root) 계정과 회장 계정만 남깁니다.
-- ※ 되돌릴 수 없습니다. 실행 전에 앱의 내정보 → 백업으로 한 번 받아 두세요.
-- 남는 것: root·회장 계정(비밀번호 그대로), 회칙, 조직·회비 설정(게스트 참가비, 미납 자동 관리), 영상 연동 설정, XbotGo 영상 목록(경기 연결만 풀림)
set search_path=public, extensions;
do $reset$
declare n int; t text;
begin
 select count(*) into n from members where role = '회장' and not coalesce(dev,false) and left_at is null;
 if n <> 1 then raise exception '회장 계정이 1명이 아닙니다 (%명) · 회원 관리에서 회장을 1명으로 맞춘 뒤 다시 실행하세요', n; end if;

 -- 경기·출책·상대팀·구장
 delete from opp_notes; delete from opponents; delete from venues;
 delete from attends; update videos set match_id = null, link_manual = false; delete from matches;
 -- 결제·회비
 delete from pays; delete from dues; delete from dues_pause; delete from dues_alerts;
 -- 회의·투표·선거·공지·요청·알림
 delete from votes; delete from polls; delete from meets;
 delete from voted; delete from tallies; delete from candidates; delete from nominations;
 delete from signups; delete from notices; delete from elections;
 delete from reqs; delete from notis;
 delete from config where k in ('notice', 'admin_note', 'rsvp_tick');
 -- 회원: root(개발자)와 회장만 남김
 delete from sessions where member_id in (select id from members where not (coalesce(dev,false) or (role = '회장' and left_at is null)));
 delete from members where not (coalesce(dev,false) or (role = '회장' and left_at is null));

 -- 번호를 1번부터 다시 (경기 #1, 결제 #1 …)
 foreach t in array array['opp_notes','opponents','venues','matches','pays','dues_pause','polls','meets','candidates','nominations','signups','notices','elections','reqs','notis'] loop
  if exists(select 1 from information_schema.columns where table_schema='public' and table_name=t and column_name='id' and is_identity='YES') then
   execute format('alter table %I alter column id restart with 1', t);
  end if;
 end loop;
end $reset$;
select '초기화 완료 · 남은 계정: ' || string_agg(name || case when coalesce(dev,false) then '(개발자)' else '(' || role || ')' end, ', ') from members;
