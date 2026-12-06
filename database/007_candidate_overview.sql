-- =====================================================================
-- Jobs Platform (Jordan) - migration 007: candidate overview (for the admin Candidates page)
-- One row per candidate with its derived status. It runs with the permissions of whoever asks,
-- so Row Level Security still applies (staff see everyone, candidates only themselves).
-- Run ONCE in Supabase SQL Editor, AFTER 001 to 006. Safe to run again.
-- =====================================================================
create or replace view public.candidate_overview with (security_invoker = true) as
select
  c.id, c.full_name, c.phone, c.nationality, c.is_jordanian, c.governorate, c.city,
  c.sector_id, c.job_title_id, c.other_title_text, c.level, c.years_experience,
  c.expected_salary_min, c.expected_salary_max, c.no_show_count, c.paid_at, c.blocked_until,
  c.phone_verified_at, c.is_active, c.created_at, c.registered_by,
  exists (select 1 from public.candidate_documents d where d.candidate_id = c.id and d.kind = 'generated_cv') as has_cv,
  case
    when not c.is_active then 'inactive'
    when c.blocked_until is not null and c.blocked_until > now() then 'blocked'
    when exists (select 1 from public.nominations n where n.candidate_id = c.id and n.status = 'hired') then 'hired'
    when exists (select 1 from public.nominations n where n.candidate_id = c.id and n.status in ('interview_scheduled','interview_done')) then 'in_interview'
    when exists (select 1 from public.nominations n where n.candidate_id = c.id and n.status in ('proposed','candidate_accepted','company_accepted')) then 'nominated'
    when c.paid_at is null then 'unpaid'
    else 'active'
  end as status
from public.candidates c;

revoke all on public.candidate_overview from anon;
grant select on public.candidate_overview to authenticated;
