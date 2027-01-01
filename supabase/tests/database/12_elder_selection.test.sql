-- An Elder choosing a pioneer category approves it; members reporting for themselves still need approval.
begin;
select plan(6);

insert into public.congregations (id, slug, name) values ('cccccccc-0000-0000-0000-000000000001', 'test-c', 'Test C');
insert into public.groups (id, congregation_id, name) values
  ('cccccccc-1111-0000-0000-000000000001', 'cccccccc-0000-0000-0000-000000000001', 'Group C1');

create function pg_temp.mkuser(p_id uuid, p_user text) returns void language plpgsql as $$
begin
  insert into auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
  values (p_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', p_user || '@example.test',
          jsonb_build_object('congregation', 'test-c', 'group_id', 'cccccccc-1111-0000-0000-000000000001',
            'full_name', 'Person ' || p_user, 'username', p_user, 'consent_privacy', 'v1', 'consent_terms', 'v1'), now(), now());
end $$;
select pg_temp.mkuser('c0000000-0000-0000-0000-00000000000a', 'elder.c');
select pg_temp.mkuser('c0000000-0000-0000-0000-00000000000c', 'pub.c');

create temp table m (id uuid);
update public.members set status = 'active', first_report_month = date_trunc('month', now() - interval '1 month')::date
 where username in ('elder.c', 'pub.c');
update public.members set role = 'elder' where username = 'elder.c';
insert into m select id from public.members where username = 'pub.c';
grant select on m to authenticated;

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

select pg_temp.as_user('c0000000-0000-0000-0000-00000000000c');
select throws_ok(
  $$ select public.submit_report(date_trunc('month', now() - interval '1 month')::date, 'auxiliary_pioneer', null, 15, 1, '', gen_random_uuid()) $$,
  'arrangement_not_approved', 'a member cannot approve themselves');

select pg_temp.as_user('c0000000-0000-0000-0000-00000000000a');
select lives_ok(
  $$ select public.submit_report_on_behalf((select id from m), date_trunc('month', now() - interval '1 month')::date,
       'auxiliary_pioneer', null, 15, 1, '', null, 'sent by phone', gen_random_uuid()) $$,
  'an Elder submits a pioneer report with no earlier arrangement');

reset role;
select is((select status::text || ' ' || aux_goal_hours || ' ' || (start_month = end_month)::text
             from public.service_arrangements where member_id = (select id from m)),
          'approved 15 true', 'auxiliary approval covers that month only');
select is((select goal_hours::int from public.reports where member_id = (select id from m)), 15, 'goal is recorded');
select is((select count(*)::int from public.audit_log where action = 'arrangement.create'
             and congregation_id = 'cccccccc-0000-0000-0000-000000000001'), 1, 'the approval is audited');
select is((select count(*)::int from public.service_arrangements where member_id = (select id from m)), 1, 'one arrangement only');

select * from finish();
rollback;
