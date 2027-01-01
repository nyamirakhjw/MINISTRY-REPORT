-- An Elder who picks a pioneer category (submitting for someone, or editing a report directly) is approving it.
-- The arrangement is recorded in the same transaction and audited, so no separate approval step is needed.
-- Auxiliary: that month only. Regular and special: from that month on, until an Elder ends it.
-- Members reporting for themselves still need an approved arrangement.

create or replace function private.ensure_arrangement(
  p_elder public.members, p_member uuid, p_kind public.report_category, p_month date, p_hours int)
returns void language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_action text := 'arrangement.decide';
begin
  if p_kind = 'publisher' or private.has_arrangement(p_member, p_kind, p_month) then return; end if;

  -- A request the member already sent for this month is approved rather than duplicated.
  update public.service_arrangements
     set status = 'approved', decided_by = p_elder.id, decided_at = now()
   where id = (select a.id from public.service_arrangements a
                where a.member_id = p_member and a.kind = p_kind and a.status = 'pending'
                  and a.start_month <= p_month and (a.end_month is null or a.end_month >= p_month)
                order by a.requested_at desc limit 1)
  returning id into v_id;

  if v_id is null then
    v_action := 'arrangement.create';
    insert into public.service_arrangements
      (congregation_id, member_id, kind, start_month, end_month, aux_goal_hours, status, decided_by, decided_at)
    values (p_elder.congregation_id, p_member, p_kind, p_month,
            case when p_kind = 'auxiliary_pioneer' then p_month end,
            case when p_kind = 'auxiliary_pioneer' then case when p_hours >= 30 then 30 else 15 end end,
            'approved', p_elder.id, now())
    returning id into v_id;
  end if;

  perform private.audit(p_elder.congregation_id, v_action, 'service_arrangements', v_id, null,
    jsonb_build_object('member_id', p_member, 'kind', p_kind, 'month', p_month, 'with_report', true));
end $$;
revoke execute on function private.ensure_arrangement(public.members, uuid, public.report_category, date, int) from public;

create or replace function public.submit_report_on_behalf(
  p_member uuid, p_month date, p_category public.report_category, p_participated boolean, p_hours int, p_studies int,
  p_comment text, p_received_at timestamptz, p_reason text, p_request_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  c public.members; t public.members; w record; n record; v_ex public.reports;
  v_now timestamptz := now(); v_recv timestamptz; v_id uuid;
begin
  c := private.require_role('elder');
  if p_request_id is null then raise exception 'request_id_required'; end if;
  select r.id into v_id from public.reports r where r.request_id = p_request_id;
  if found then return v_id; end if;
  select * into t from public.members where id = p_member;
  if not found or t.congregation_id <> c.congregation_id or t.status not in ('active', 'inactive') then raise exception 'not_found'; end if;
  if p_month is null or p_month <> date_trunc('month', p_month)::date then raise exception 'bad_month'; end if;
  if t.first_report_month is not null and p_month < t.first_report_month then raise exception 'before_first_month'; end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'reason_required'; end if;

  select * into w from public.report_window(c.congregation_id, p_month);
  if w.opens_at is null then raise exception 'no_window'; end if;
  if v_now < w.opens_at then raise exception 'window_not_open'; end if;
  v_recv := coalesce(p_received_at, v_now);
  if v_recv > v_now + interval '5 minutes' then raise exception 'received_in_future'; end if;
  if v_recv < w.opens_at then raise exception 'received_before_open'; end if;
  v_recv := least(v_recv, v_now);

  perform private.ensure_arrangement(c, t.id, p_category, p_month, p_hours);
  select * into n from private.normalize_report(p_category, p_participated, p_hours, p_studies, p_comment);

  select * into v_ex from public.reports r where r.member_id = t.id and r.month = p_month for update;
  if found then
    if v_ex.status <> 'not_reported' then raise exception 'already_submitted'; end if;
    update public.reports
       set status = 'submitted', category = p_category, participated = n.participated, hours = n.hours, studies = n.studies,
           comment = n.comment, goal_hours = private.goal_for(t.id, p_category, p_month), submitted_via = 'elder',
           submitted_by = c.id, received_at = v_recv, is_late = v_recv >= w.on_time_until, request_id = p_request_id,
           server_received_at = v_now, version = v_ex.version + 1
     where id = v_ex.id returning id into v_id;
  else
    insert into public.reports (congregation_id, member_id, month, category, participated, hours, studies, comment, goal_hours,
                                submitted_via, submitted_by, received_at, is_late, request_id)
    values (c.congregation_id, t.id, p_month, p_category, n.participated, n.hours, n.studies, n.comment,
            private.goal_for(t.id, p_category, p_month), 'elder', c.id, v_recv, v_recv >= w.on_time_until, p_request_id)
    returning id into v_id;
  end if;
  perform private.audit(c.congregation_id, case when t.id = c.id then 'report.on_behalf_self' else 'report.on_behalf' end,
    'reports', v_id, null, jsonb_build_object('month', p_month, 'received_at', v_recv), btrim(p_reason));
  if t.user_id is not null then
    perform private.notify(t.id, 'report_submitted_on_behalf', jsonb_build_object('month', p_month, 'by', c.full_name), null, true);
  end if;
  return v_id;
end $$;

-- Only where corrections are installed. If they are added later, run this file again.
do $guard$
begin
  if to_regclass('public.report_corrections') is null then return; end if;
  execute $fn$
create or replace function public.elder_edit_report(
  p_correction_id uuid, p_category public.report_category, p_participated boolean, p_hours int, p_studies int,
  p_comment text, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.members; corr public.report_corrections; r public.reports; n record;
begin
  c := private.require_role('elder');
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'reason_required'; end if;
  select * into corr from public.report_corrections where id = p_correction_id for update;
  if not found or corr.congregation_id <> c.congregation_id or corr.status <> 'pending' then raise exception 'not_pending'; end if;
  select * into r from public.reports where id = corr.report_id for update;
  perform private.ensure_arrangement(c, r.member_id, p_category, r.month, p_hours);
  select * into n from private.normalize_report(p_category, p_participated, p_hours, p_studies, p_comment);
  update public.reports
     set category = p_category, participated = n.participated, hours = n.hours, studies = n.studies, comment = n.comment,
         goal_hours = private.goal_for(r.member_id, p_category, r.month), was_corrected = true,
         last_edited_by = c.id, last_edited_at = now(), version = r.version + 1
   where id = r.id;
  update public.report_corrections set status = 'approved', decided_by = c.id, decided_at = now(), decision_note = btrim(p_reason) where id = corr.id;
  perform private.audit(c.congregation_id, 'correction.edit_directly', 'reports', r.id,
    jsonb_build_object('category', r.category, 'hours', r.hours, 'studies', r.studies),
    jsonb_build_object('category', p_category, 'hours', n.hours, 'studies', n.studies), btrim(p_reason));
  perform private.notify(corr.requested_by, 'correction_decided', jsonb_build_object('approved', true, 'note', btrim(p_reason)), null, true);
end $$;
  $fn$;
end $guard$;
