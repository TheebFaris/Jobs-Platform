-- =====================================================================
-- Jobs Platform (Jordan) - migration 006: notifications + settings
-- Implements the approved notification spec: templates (Arabic/English), user preferences,
-- an outbox that a background worker will send (push / email), in-app notifications,
-- call tasks for candidates without the app, quiet hours, de-duplication,
-- and a settings table so numbers like the block length are editable from the admin Settings page.
-- Run ONCE in Supabase SQL Editor, AFTER 001 to 005.
-- =====================================================================

-- ---------- Settings (editable by admins; read by staff) ----------
create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null,
  updated_by uuid references public.profiles(id),
  updated_at timestamptz not null default now()
);
alter table public.app_settings enable row level security;
drop policy if exists settings_staff_read on public.app_settings;
create policy settings_staff_read on public.app_settings for select to authenticated using (public.is_staff());
drop policy if exists settings_admin_write on public.app_settings;
create policy settings_admin_write on public.app_settings for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

insert into public.app_settings (key, value) values
  ('block_days', '14'),
  ('quiet_start', '"22:00"'),
  ('quiet_end', '"07:00"'),
  ('candidate_fee_jd', '5'),
  ('reminder_hours', '[24, 1]'),
  ('escalation_hours', '[12, 24]'),
  ('match_review_years', '0.5'),
  ('match_review_pct', '10'),
  ('match_salary_gap_jd', '200'),
  ('unassigned_alert_hours', '2'),
  ('no_nomination_alert_hours', '24')
on conflict (key) do nothing;

create or replace function public.setting_text(p_key text, p_default text) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select value #>> '{}' from public.app_settings where key = p_key), p_default)
$$;

-- ---------- Language preference ----------
alter table public.profiles add column if not exists preferred_language text not null default 'ar'
  check (preferred_language in ('ar','en'));

-- ---------- Templates, preferences, outbox, call tasks ----------
create table if not exists public.notification_templates (
  event_key text not null,
  channel text not null check (channel in ('push','in_app','email')),
  audience text not null check (audience in ('candidate','company','staff')),
  category text not null check (category in ('account','payments','nominations','interviews','results','community','system')),
  critical boolean not null default false,        -- critical events ignore user preferences and quiet hours
  title_ar text not null, body_ar text not null,
  title_en text not null, body_en text not null,
  primary key (event_key, channel)
);
alter table public.notification_templates enable row level security;
drop policy if exists tpl_staff_all on public.notification_templates;
create policy tpl_staff_all on public.notification_templates for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

create table if not exists public.notification_prefs (
  profile_id uuid not null references public.profiles(id) on delete cascade,
  category text not null check (category in ('account','payments','nominations','interviews','results','community','system')),
  enabled boolean not null default true,
  primary key (profile_id, category)
);
alter table public.notification_prefs enable row level security;
drop policy if exists prefs_own on public.notification_prefs;
create policy prefs_own on public.notification_prefs for all to authenticated
  using (profile_id = auth.uid()) with check (profile_id = auth.uid());
drop policy if exists prefs_staff_read on public.notification_prefs;
create policy prefs_staff_read on public.notification_prefs for select to authenticated using (public.is_staff());

create table if not exists public.notification_outbox (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  event_key text not null,
  channel text not null check (channel in ('push','email')),
  payload jsonb not null default '{}'::jsonb,
  scheduled_for timestamptz not null default now(),
  status text not null default 'pending' check (status in ('pending','sent','failed','skipped')),
  attempts int not null default 0,
  last_error text,
  sent_at timestamptz,
  dedupe_key text unique,
  created_at timestamptz not null default now()
);
create index if not exists outbox_due_idx on public.notification_outbox (status, scheduled_for);
alter table public.notification_outbox enable row level security;
drop policy if exists outbox_staff_all on public.notification_outbox;
create policy outbox_staff_all on public.notification_outbox for all to authenticated
  using (public.is_staff()) with check (public.is_staff());
drop policy if exists outbox_own_read on public.notification_outbox;
create policy outbox_own_read on public.notification_outbox for select to authenticated using (profile_id = auth.uid());

-- Candidates without the app (registered by our team) get a phone call instead
create table if not exists public.call_tasks (
  id uuid primary key default gen_random_uuid(),
  candidate_id uuid not null references public.candidates(id) on delete cascade,
  event_key text not null,
  note text,
  due_at timestamptz not null default now(),
  done_at timestamptz,
  done_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);
create index if not exists call_tasks_open_idx on public.call_tasks (due_at) where done_at is null;
alter table public.call_tasks enable row level security;
drop policy if exists calls_staff_all on public.call_tasks;
create policy calls_staff_all on public.call_tasks for all to authenticated
  using (public.is_staff()) with check (public.is_staff());
drop policy if exists calls_registrar_read on public.call_tasks;
create policy calls_registrar_read on public.call_tasks for select to authenticated
  using (public.registrar_owns_candidate(candidate_id));

-- ---------- Event catalogue (texts from the approved spec) ----------
insert into public.notification_templates (event_key, channel, audience, category, critical, title_ar, body_ar, title_en, body_en)
select v.k, ch.c, v.aud, v.cat, v.crit, v.tar, v.bar, v.ten, v.ben
from (values
 -- candidate: push + in-app
 ('payment_confirmed','candidate','payments',true,'تم تأكيد دفعتك','سيرتك جاهزة للترشيح.','Payment confirmed','Your CV is ready to be nominated.'),
 ('payment_rejected','candidate','payments',true,'تعذّر تأكيد دفعتك','افتح التطبيق لمعرفة السبب.','Payment could not be confirmed','Open the app to see why.'),
 ('cv_ready','candidate','account',false,'سيرتك الذاتية جاهزة','راجعها واعتمدها.','Your CV is ready','Review and approve it.'),
 ('nomination_new','candidate','nominations',false,'شركة مهتمة بسيرتك','افتح التطبيق لتقرر.','A company is interested in your CV','Open the app to decide.'),
 ('company_approved_cv','candidate','nominations',false,'الشركة وافقت على سيرتك','اختر أوقات المقابلة.','The company approved your CV','Choose your interview times.'),
 ('interview_confirmed','candidate','interviews',true,'تم تأكيد مقابلتك','يوم {date} الساعة {time}.','Interview confirmed','On {date} at {time}.'),
 ('reminder_24h','candidate','interviews',true,'مقابلتك بكرة','الساعة {time}. أكّد حضورك.','Your interview is tomorrow','At {time}. Please confirm.'),
 ('reminder_1h','candidate','interviews',true,'مقابلتك بعد ساعة','اضغط للانضمام.','Your interview is in 1 hour','Tap to join.'),
 ('interview_changed','candidate','interviews',true,'تغيّر موعد مقابلتك','افتح التطبيق للتفاصيل.','Your interview changed','Open the app for details.'),
 ('rate_interview','candidate','interviews',false,'كيف كانت مقابلتك؟','قيّمها بدقيقة.','How was your interview?','Rate it in a minute.'),
 ('hired','candidate','results',false,'مبروك!','تم توظيفك.','Congratulations!','You have been hired.'),
 ('probation_followup','candidate','results',false,'كيف كانت فترة التجربة؟','جاوب بسؤالين.','How was your probation period?','Answer two quick questions.'),
 ('blocked','candidate','nominations',true,'تم إيقاف ترشيحك مؤقتاً','حتى {date}.','Nominations paused','Until {date}.'),
 ('contest_winner','candidate','community',false,'فكرتك فازت!','فكرتك فازت بمسابقة الشهر.','Your idea won!','Your idea won this month''s contest.'),
 -- company: email + in-app
 ('reg_received','company','account',false,'استلمنا طلب تسجيلكم','سنراجع السجل التجاري قريباً.','We received your registration','We will review the commercial registration shortly.'),
 ('company_approved','company','account',true,'تم اعتماد شركتكم','يمكنكم الآن إرسال طلبات التوظيف.','Your company is approved','You can now send hiring requests.'),
 ('company_rejected','company','account',true,'تعذّر اعتماد الشركة','السبب: {reason}','Your company could not be approved','Reason: {reason}'),
 ('request_received','company','nominations',false,'استلمنا طلبكم','بدأنا البحث عن المرشحين المناسبين.','We received your request','We started looking for suitable candidates.'),
 ('shortlist_ready','company','nominations',false,'قائمة المرشحين جاهزة','افتحوا لوحتكم للمراجعة.','Your shortlist is ready','Open your dashboard to review.'),
 ('interview_confirmed_company','company','interviews',true,'تم تأكيد المقابلة','{name} يوم {date} الساعة {time}.','Interview confirmed','{name} on {date} at {time}.'),
 ('evaluation_required','company','interviews',true,'تقييم المقابلة مطلوب','قيّموا المقابلة لمتابعة الترشيحات.','Interview evaluation needed','Please evaluate the interview to continue.'),
 ('candidate_no_show','company','interviews',true,'غاب المرشح عن المقابلة','سنرشّح بديلاً لكم.','The candidate did not attend','We will nominate a replacement.'),
 ('sub_expiring','company','account',false,'اشتراككم ينتهي قريباً','بعد {days} يوم.','Your subscription ends soon','In {days} days.'),
 -- staff: in-app
 ('company_pending','staff','system',false,'شركة جديدة بانتظار الاعتماد','{name}','New company awaiting approval','{name}'),
 ('payment_pending','staff','payments',false,'دفعة جديدة بانتظار التأكيد','{reference}','New payment awaiting confirmation','{reference}'),
 ('request_unassigned','staff','system',false,'طلب بلا منسق','{company}','Request without a coordinator','{company}'),
 ('request_no_nominations','staff','system',false,'طلب بلا ترشيحات','{company}','Request with no nominations','{company}'),
 ('candidate_review','staff','system',false,'مرشح بحالة مراجعة','{name}','Candidate needs review','{name}'),
 ('no_show_staff','staff','interviews',false,'غياب عن مقابلة','{name}','Interview no-show','{name}')
) as v(k, aud, cat, crit, tar, bar, ten, ben)
cross join lateral (select unnest(case v.aud
    when 'candidate' then array['push','in_app'] when 'company' then array['email','in_app'] else array['in_app'] end) as c) ch
on conflict (event_key, channel) do nothing;

-- ---------- Sending API (called by triggers and by server code) ----------
create or replace function public.render_template(p_text text, p_payload jsonb) returns text
language plpgsql immutable as $$
declare k text; v text; out text := p_text;
begin
  for k, v in select key, value from jsonb_each_text(coalesce(p_payload, '{}'::jsonb)) loop
    out := replace(out, '{' || k || '}', v);
  end loop;
  return out;
end $$;

-- Next moment outside quiet hours, in Amman time. Returns p_at itself when it is not quiet.
create or replace function public.after_quiet_hours(p_at timestamptz) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare qs time := public.setting_text('quiet_start', '22:00')::time; qe time := public.setting_text('quiet_end', '07:00')::time;
        l timestamp := p_at at time zone 'Asia/Amman'; lt time := (p_at at time zone 'Asia/Amman')::time;
begin
  if qs > qe then                                     -- window crosses midnight (22:00 to 07:00)
    if lt >= qs then return ((l::date + 1) + qe) at time zone 'Asia/Amman';
    elsif lt < qe then return (l::date + qe) at time zone 'Asia/Amman'; end if;
  elsif lt >= qs and lt < qe then
    return (l::date + qe) at time zone 'Asia/Amman';
  end if;
  return p_at;
end $$;

create or replace function public.queue_notification(
  p_profile uuid, p_event text, p_payload jsonb default '{}'::jsonb, p_dedupe text default null, p_delay interval default interval '0'
) returns int language plpgsql security definer set search_path = public as $$
declare t record; lang text; allowed boolean; sched timestamptz; ttl text; bdy text; n int := 0;
begin
  select preferred_language into lang from public.profiles where id = p_profile and is_active;
  if lang is null then return 0; end if;
  for t in select * from public.notification_templates where event_key = p_event loop
    if not t.critical then
      select enabled into allowed from public.notification_prefs where profile_id = p_profile and category = t.category;
      if allowed is false then continue; end if;
    end if;
    ttl := public.render_template(case when lang = 'en' then t.title_en else t.title_ar end, p_payload);
    bdy := public.render_template(case when lang = 'en' then t.body_en else t.body_ar end, p_payload);
    if t.channel = 'in_app' then
      if p_dedupe is not null and exists (select 1 from public.notifications where profile_id = p_profile and data ->> 'dedupe' = p_dedupe) then continue; end if;
      insert into public.notifications (profile_id, kind, title, body, data)
        values (p_profile, p_event, ttl, bdy, coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('dedupe', p_dedupe));
    else
      sched := now() + p_delay;
      if not t.critical then sched := public.after_quiet_hours(sched); end if;
      insert into public.notification_outbox (profile_id, event_key, channel, payload, scheduled_for, dedupe_key)
        values (p_profile, p_event, t.channel, jsonb_build_object('title', ttl, 'body', bdy, 'data', p_payload), sched,
                case when p_dedupe is null then null else p_dedupe || ':' || p_profile || ':' || t.channel end)
        on conflict (dedupe_key) do nothing;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.queue_for_candidate(p_candidate uuid, p_event text, p_payload jsonb default '{}'::jsonb, p_dedupe text default null, p_delay interval default interval '0')
returns int language plpgsql security definer set search_path = public as $$
declare prof uuid;
begin
  select profile_id into prof from public.candidates where id = p_candidate;
  if prof is null then
    insert into public.call_tasks (candidate_id, event_key, note, due_at)
      values (p_candidate, p_event, p_payload::text, now() + p_delay);
    return 0;
  end if;
  return public.queue_notification(prof, p_event, p_payload, p_dedupe, p_delay);
end $$;

create or replace function public.queue_for_staff(p_event text, p_payload jsonb default '{}'::jsonb, p_dedupe text default null)
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select id from public.profiles where role in ('admin','coordinator') and is_active loop
    n := n + public.queue_notification(r.id, p_event, p_payload, p_dedupe);
  end loop;
  return n;
end $$;

create or replace function public.queue_for_company(p_company uuid, p_event text, p_payload jsonb default '{}'::jsonb, p_dedupe text default null)
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select profile_id from public.company_members where company_id = p_company loop
    n := n + public.queue_notification(r.profile_id, p_event, p_payload, p_dedupe);
  end loop;
  return n;
end $$;

-- Only server code and triggers may call these directly
revoke execute on function public.queue_notification(uuid, text, jsonb, text, interval) from public, anon, authenticated;
revoke execute on function public.queue_for_candidate(uuid, text, jsonb, text, interval) from public, anon, authenticated;
revoke execute on function public.queue_for_staff(text, jsonb, text) from public, anon, authenticated;
revoke execute on function public.queue_for_company(uuid, text, jsonb, text) from public, anon, authenticated;

-- ---------- Automatic events ----------
-- Payments: new pending payment -> staff; confirmed / rejected -> candidate
create or replace function public.notify_payment_created() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'pending' then
    perform public.queue_for_staff('payment_pending', jsonb_build_object('reference', new.reference_code), 'pay-new-' || new.id);
  end if;
  return new;
end $$;
drop trigger if exists payments_notify_created on public.payments;
create trigger payments_notify_created after insert on public.payments for each row execute function public.notify_payment_created();

create or replace function public.notify_payment_decided() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'confirmed' and old.status <> 'confirmed' then
    perform public.queue_for_candidate(new.candidate_id, 'payment_confirmed', '{}'::jsonb, 'pay-ok-' || new.id);
  elsif new.status = 'rejected' and old.status <> 'rejected' then
    perform public.queue_for_candidate(new.candidate_id, 'payment_rejected', jsonb_build_object('reason', coalesce(new.reject_reason, '')), 'pay-no-' || new.id);
  end if;
  return new;
end $$;
drop trigger if exists payments_notify_decided on public.payments;
create trigger payments_notify_decided after update of status on public.payments for each row execute function public.notify_payment_decided();

-- Companies: new pending -> staff; approved / rejected -> company users
create or replace function public.notify_company_created() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'pending' then
    perform public.queue_for_staff('company_pending', jsonb_build_object('name', new.name), 'co-new-' || new.id);
  end if;
  return new;
end $$;
drop trigger if exists companies_notify_created on public.companies;
create trigger companies_notify_created after insert on public.companies for each row execute function public.notify_company_created();

create or replace function public.notify_company_decided() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' and old.status in ('pending','rejected') then
    perform public.queue_for_company(new.id, 'company_approved', '{}'::jsonb, 'co-ok-' || new.id);
  elsif new.status = 'rejected' and old.status is distinct from 'rejected' then
    perform public.queue_for_company(new.id, 'company_rejected', jsonb_build_object('reason', coalesce(new.rejection_reason, '')), 'co-no-' || new.id || '-' || extract(epoch from now())::bigint);
  end if;
  return new;
end $$;
drop trigger if exists companies_notify_decided on public.companies;
create trigger companies_notify_decided after update of status on public.companies for each row execute function public.notify_company_decided();

-- No-show rule: the block length now comes from Settings (default 14 days), and the candidate is told
create or replace function public.interview_no_show() returns trigger
language plpgsql security definer set search_path = public as $$
declare cand uuid; days int := public.setting_text('block_days', '14')::int; blocked timestamptz; cnt int;
begin
  if new.status = 'candidate_no_show' and old.status is distinct from 'candidate_no_show' then
    select candidate_id into cand from public.nominations where id = new.nomination_id;
    update public.candidates set
      no_show_count = no_show_count + 1,
      blocked_until = case when no_show_count + 1 >= 2 then now() + make_interval(days => days) else blocked_until end,
      blocked_reason = case when no_show_count + 1 >= 2 then 'Two interview no-shows' else blocked_reason end
    where id = cand returning blocked_until, no_show_count into blocked, cnt;
    if cnt >= 2 then
      perform public.queue_for_candidate(cand, 'blocked', jsonb_build_object('date', to_char(blocked at time zone 'Asia/Amman', 'YYYY-MM-DD')), 'block-' || new.id);
    end if;
    perform public.queue_for_staff('no_show_staff', jsonb_build_object('name', (select full_name from public.candidates where id = cand)), 'noshow-' || new.id);
  end if;
  return new;
end $$;
