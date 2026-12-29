-- 패치3 (12/29): root(개발자) 모든 권한 — 카풀에서 게스트 연락처도 보이게
-- patch.sql → patch2.sql 다음에 실행
set search_path=public, extensions;
create or replace function ride(p_token text, p_action text, p_d jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare me members; mid bigint; rid bigint; r rides; n int; who bigint; t text; old bigint; w boolean;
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
 perform _ride_fill(id) from rides where match_id=mid;

 if p_action = 'list' then
 return jsonb_build_object(
 'rides', coalesce((select jsonb_agg(jsonb_build_object('id',rd.id,'driver_id',rd.driver_id,'driver',d.name,'photo',d.photo,'model',d.car->>'model','plate',d.car->>'plate',
 'depart',rd.depart,'seats',rd.seats,'areas',rd.areas,
 'pax', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at) from ride_pax x join members m on m.id=x.member_id where x.ride_id=rd.id),'[]'::jsonb),
 'wait', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at) from ride_pax x join members m on m.id=x.member_id where x.wait_ride=rd.id and x.ride_id is null),'[]'::jsonb),
 'gpax', coalesce((select jsonb_agg(jsonb_build_object('gid',g.id,'name',g.name,'pickup',g.pickup,'contact',case when rd.driver_id=me.id or me.role in ('회장','부회장','총무','감독','코치') or coalesce(me.dev,false) then g.contact end) order by g.id) from guest_regs g where g.ride_id=rd.id),'[]'::jsonb)) order by rd.created_at)
 from rides rd join members d on d.id=rd.driver_id where rd.match_id=mid),'[]'::jsonb),
 'reqs', coalesce((select jsonb_agg(jsonb_build_object('id',x.member_id,'name',m.name,'pickup',x.pickup) order by x.at)
 from ride_pax x join members m on m.id=x.member_id where x.match_id=mid and x.ride_id is null and x.wait_ride is null),'[]'::jsonb),
 'greqs', coalesce((select jsonb_agg(jsonb_build_object('gid',g.id,'name',g.name,'pickup',g.pickup,'at',g.created_at) order by g.created_at) from guest_regs g where g.match_id=mid and g.ride_want and g.ride_id is null),'[]'::jsonb),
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
 if (select _ride_used(id) from rides where match_id=mid and driver_id=me.id) > n then return _err('이미 탄 사람이 더 많아요. 먼저 내리기를 해 주세요'); end if;
 perform _ride_fill(id) from rides where match_id=mid and driver_id=me.id;
 return jsonb_build_object('ok',true);
 elsif p_action = 'close' then
 select * into r from rides where match_id=mid and driver_id=me.id;
 if r.id is null then return jsonb_build_object('ok',true); end if;
 perform _notify(array(select member_id from ride_pax where ride_id=r.id or wait_ride=r.id), '카풀 운행 취소', me.name||'님 차 운행이 취소되어 픽업 요청으로 바뀌었어요. 다른 차를 골라 주세요', '#/match/'||mid);
 update ride_pax set ride_id=null, wait_ride=null where ride_id=r.id or wait_ride=r.id; delete from rides where id=r.id;
 return jsonb_build_object('ok',true);
 elsif p_action = 'join' then
 -- ride_id 있으면 그 차에 탑승, 없으면 픽업 요청만
 rid := nullif(p_d->>'ride_id','')::bigint;
 if exists(select 1 from rides where match_id=mid and driver_id=me.id) then return _err('운전자는 다른 차에 탈 수 없어요 (먼저 운행 취소)'); end if;
 t := left(trim(coalesce(nullif(p_d->>'pickup',''), me.pickup, '')),120);
 if t = '' then return _err('픽업 위치를 적어 주세요'); end if;
 select ride_id into old from ride_pax where match_id=mid and member_id=me.id;
 w := false;
 if rid is not null then
 select * into r from rides where id=rid and match_id=mid for update;
 if r.id is null then return _err('운행이 취소된 차입니다'); end if;
 if old is distinct from rid and _ride_used(rid) - (select count(*) from ride_pax where ride_id=rid and member_id=me.id) >= r.seats then
  if not coalesce((p_d->>'wait')::boolean,false) then return _err('자리가 다 찼어요 · 대기 신청을 해 주세요'); end if;
  w := true;
 end if;
 end if;
 if old is not distinct from rid and rid is not null then
  update ride_pax set pickup=t where match_id=mid and member_id=me.id; return jsonb_build_object('ok',true);
 end if;
 insert into ride_pax(match_id, member_id, ride_id, wait_ride, pickup) values(mid, me.id, case when w then null else rid end, case when w then rid end, t)
 on conflict(match_id, member_id) do update set ride_id=excluded.ride_id, wait_ride=excluded.wait_ride, pickup=excluded.pickup, at=now();
 if old is not null and old is distinct from rid then perform _ride_fill(old); end if;
 if w then perform _notify(array[r.driver_id], '카풀 대기', me.name||'님이 대기를 신청했어요 · 자리가 나면 순서대로 자동 탑승', '#/match/'||mid);
  return jsonb_build_object('ok',true,'wait',(select count(*) from ride_pax where wait_ride=rid and ride_id is null));
 elsif rid is not null then perform _notify(array[r.driver_id], '카풀 탑승', me.name||'님이 탔어요 · 픽업: '||t, '#/match/'||mid);
 else perform _notify(array(select driver_id from rides where match_id=mid), '픽업 요청', me.name||'님이 픽업을 요청했어요 · '||t, '#/match/'||mid); end if;
 return jsonb_build_object('ok',true);
 elsif p_action = 'leave' then
 select rd.driver_id, rd.id into who, old from ride_pax x join rides rd on rd.id=x.ride_id where x.match_id=mid and x.member_id=me.id;
 delete from ride_pax where match_id=mid and member_id=me.id;
 if who is not null then perform _notify(array[who], '카풀 하차', me.name||'님이 탑승을 취소했어요', '#/match/'||mid); perform _ride_fill(old); end if;
 return jsonb_build_object('ok',true);
 elsif p_action in ('kick','pick','gpick','gdrop') then
 -- 운전자: 탑승자 내리기(픽업 요청으로 되돌림) / 픽업 요청자 태우기
 select * into r from rides where match_id=mid and driver_id=me.id for update;
 if r.id is null then return _err('먼저 이번 경기 운행을 켜 주세요'); end if;
 who := nullif(p_d->>'member_id','')::bigint;
 if p_action = 'gpick' then
  if _ride_used(r.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
  update guest_regs set ride_id=r.id where id=(p_d->>'gid')::bigint and match_id=mid and ride_want and ride_id is null;
  if not found then return _err('이미 다른 차에 배정된 게스트예요'); end if;
  return jsonb_build_object('ok',true,'contact',(select contact from guest_regs where id=(p_d->>'gid')::bigint));
 elsif p_action = 'gdrop' then
  update guest_regs set ride_id=null where id=(p_d->>'gid')::bigint and ride_id=r.id;
  perform _ride_fill(r.id); return jsonb_build_object('ok',true);
 elsif p_action = 'kick' then
 t := left(trim(coalesce(p_d->>'reason','')),80);
 if t = '' then return _err('내리는 사유를 적어 주세요'); end if;
 update ride_pax set ride_id=null, wait_ride=null where match_id=mid and member_id=who and ride_id=r.id;
 if found then perform _notify(array[who], '카풀 하차', me.name||'님 차에서 내려졌어요 · 사유: '||t||' · 다른 차를 골라 주세요', '#/match/'||mid); perform _ride_fill(r.id); end if;
 else
 if _ride_used(r.id) >= r.seats then return _err('자리가 다 찼어요'); end if;
 update ride_pax set ride_id=r.id, at=now() where match_id=mid and member_id=who and ride_id is null and wait_ride is null;
 if not found then return _err('이미 다른 차에 탔어요'); end if;
 perform _notify(array[who], '카풀 확정', me.name||'님 차로 픽업해요'||case when r.depart<>'' then ' · '||r.depart||' 출발' else '' end, '#/match/'||mid);
 end if;
 return jsonb_build_object('ok',true);
 end if;
 return _err('알 수 없는 요청');
end $$;
grant execute on function ride(text,text,jsonb) to anon, authenticated;

-- setup2.sql 이 모든 함수 권한을 거두므로, setup.sql 에서 만든 화면용 함수 권한을 다시 줌
grant execute on function back_taken(text), ride(text,text,jsonb), ledger(text,int), webpush(text,text,jsonb), webpush_work(text,text,jsonb), ops(text,text,jsonb), leaving(text) to anon, authenticated;
select '설치 완료' as result;
