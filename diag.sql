-- WKFC 진단 (읽기 전용): 경기 목록 · 운영진 권한 · 자동 작업 상태를 한 표로 보여 줍니다. 아무것도 바꾸지 않습니다.
select * from (
 select 1 o, '① 경기 (11/25~1/31)' 구분, to_char(starts_at at time zone 'Asia/Shanghai','MM/DD(Dy) HH24:MI') 항목,
   title || coalesce(' vs '||opponent,'') || case when coalesce(canceled,false) then ' [취소됨]' else '' end 내용,
   '만든 사람 '||coalesce(by_name,'-')||' · '||to_char(created_at at time zone 'Asia/Shanghai','MM/DD HH24:MI') 비고, starts_at s
  from matches where starts_at >= '2026-11-25' and starts_at < '2027-02-01'
 union all
 select 2, '② 운영진·내 권한', name, role || case when coalesce(dev,false) then ' (개발자)' else '' end || case when coalesce(auditor,false) then ' · 감사' else '' end,
   case when approved then '승인' else '미승인' end || case when left_at is not null then ' · 탈퇴' else '' end || case when leaving_at is not null then ' · 탈퇴 예정' else '' end, null
  from members where role in ('회장','부회장','총무','감독','코치') or coalesce(dev,false) or name = '한병진'
 union all
 select 3, '③ 경기 개수', '전체 / 앞으로 / 취소', (select count(*) from matches)||' / '||(select count(*) from matches where starts_at > now())||' / '||(select count(*) from matches where coalesce(canceled,false)), '', null
 union all
 select 4, '④ 회비 관리', coalesce((select v::text from config where k='dues'),'-'), '탈퇴 예정 '||(select count(*) from members where leaving_at is not null)||'명', '', null
) t order by o, s nulls last, 항목;
