-- 그 지점은 뭐래? schema — paste into Supabase SQL editor

create table reports (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  bank text not null,
  branch text not null,
  outcome text not null check (outcome in ('승인','한도축소','거절','보류')),
  tags text[] not null default '{}',
  detail text
);

alter table reports enable row level security;
create policy "anyone reads" on reports for select using (true);
create policy "anyone inserts" on reports for insert with check (true);
-- v2 anti-abuse: enable anonymous sign-ins in Auth settings, then replace the
-- insert policy with: with check (auth.uid() is not null)

alter publication supabase_realtime add table reports;

create view branch_conflicts as
select bank, tag,
  array_agg(distinct branch || ' → ' || outcome) as what_they_said,
  count(*) as report_count
from reports, lateral unnest(tags) as tag
where created_at > now() - interval '90 days'
group by bank, tag
having count(distinct outcome) > 1 and count(*) >= 2;

-- API role access (needed when the table is created via SQL)
grant usage on schema public to anon, authenticated;
grant select, insert on public.reports to anon, authenticated;
grant select on public.branch_conflicts to anon, authenticated;

-- v1.1: loan type
alter table public.reports add column if not exists loan_type text not null default '전세'
  check (loan_type in ('전세','주담대','신용'));

-- ===================== v2: anonymous auth, rate limit, takedowns =====================
-- Requires: Auth → Providers → Anonymous sign-ins enabled.
alter table reports add column if not exists user_id uuid default auth.uid();
update reports set user_id = '00000000-0000-4000-8000-000000000001' where user_id is null; -- backfill legacy rows
alter table reports add column if not exists hidden boolean not null default false;

create table if not exists flags (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  report_id uuid not null references reports(id),
  user_id uuid not null default auth.uid(),
  reason text check (char_length(reason) <= 200),
  unique (report_id, user_id)
);
alter table flags enable row level security;
create policy "authed flag" on flags for insert
  with check (auth.uid() is not null and user_id = auth.uid());
grant insert on flags to anon, authenticated;

create index if not exists reports_tags_gin on reports using gin (tags);
create index if not exists reports_created_at on reports (created_at desc);

drop view if exists branch_conflicts;
create view branch_conflicts with (security_invoker = on) as
select bank, loan_type, tag,
  array_agg(distinct branch || ' → ' || outcome) as what_they_said,
  count(distinct user_id) as reporters,
  count(*) as report_count
from reports, lateral unnest(tags) as tag
where created_at > now() - interval '90 days' and not hidden
group by bank, loan_type, tag
having count(distinct outcome) > 1 and count(distinct user_id) >= 2;
grant select on branch_conflicts to anon, authenticated;

-- lock writes to anonymous-auth sessions (apply after the client signs in anonymously)
alter table public.reports alter column user_id set not null;
drop policy if exists "anyone inserts" on public.reports;
drop policy if exists "authed inserts" on public.reports;
create policy "authed inserts" on public.reports for insert
  with check (auth.uid() is not null and user_id = auth.uid());
create or replace function public.enforce_report_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.reports
      where user_id = new.user_id
      and created_at > now() - interval '1 day') >= 3 then
    raise exception 'daily report limit reached';
  end if;
  new.branch := trim(regexp_replace(new.branch, '(지점|점)$', ''));
  new.detail := left(new.detail, 300);
  return new;
end $$;
drop trigger if exists report_limit on public.reports;
create trigger report_limit before insert on public.reports
  for each row execute function public.enforce_report_limit();
alter table public.reports drop constraint if exists detail_len;
alter table public.reports add constraint detail_len check (char_length(detail) <= 300);
-- To hide a report: update reports set hidden = true where id = '...';  Review: select * from flags order by created_at desc;

-- ===================== v4: loan terms, confirmations, and branch summaries =====================
begin;

alter table public.reports
  add column offered_rate numeric(5,2) check (offered_rate between 0 and 100),
  add column limit_percent numeric(5,2) check (limit_percent between 0 and 100),
  add column processing_days integer check (processing_days between 0 and 365),
  add column extra_documents text[] check (
    array_position(extra_documents, null) is null and
    extra_documents <@ array['소득증빙','재직증명서','주민등록등본','가족관계증명서','임대차계약서','등기부등본']::text[]
  );

create table public.confirmations (
  report_id uuid not null references public.reports(id) on delete cascade,
  user_id uuid not null default auth.uid(),
  primary key (report_id, user_id)
);
alter table public.confirmations enable row level security;
revoke all on public.confirmations from public, anon, authenticated;
grant insert (report_id, user_id) on public.confirmations to authenticated;
create policy "authed confirm visible report" on public.confirmations for insert to authenticated
  with check (auth.uid() = user_id and exists (
    select 1 from public.reports r where r.id = confirmations.report_id and not r.hidden
  ));

-- This view exposes aggregates only, never confirmation identities.
create view public.report_confirmation_counts as
select c.report_id, count(*) as confirmation_count,
       coalesce(bool_or(c.user_id = auth.uid()), false) as confirmed_by_me
from public.confirmations c
join public.reports r on r.id = c.report_id
where not r.hidden
group by c.report_id;
revoke all on public.report_confirmation_counts from public, anon, authenticated;
grant select on public.report_confirmation_counts to anon, authenticated;

create extension if not exists pg_trgm with schema extensions;
set local search_path = public, extensions, pg_catalog;
create index reports_visible_branch_search on public.reports using gin (lower(branch) gin_trgm_ops)
  where not hidden;
create index reports_visible_bank_loan_created on public.reports (bank, loan_type, created_at desc)
  where not hidden;

create function public.filtered_reports_v4(
  p_bank text, p_loan text, p_tags text[], p_query text, p_recent boolean
)
returns table (
  id uuid, created_at timestamptz, bank text, branch text, loan_type text,
  outcome text, tags text[], detail text, offered_rate numeric,
  limit_percent numeric, processing_days integer, extra_documents text[]
)
language sql stable security invoker as $$
  select r.id, r.created_at, r.bank, r.branch, r.loan_type, r.outcome, r.tags, r.detail,
         r.offered_rate, r.limit_percent, r.processing_days, r.extra_documents
  from public.reports r
  where not r.hidden
    and (p_bank is null or r.bank = p_bank)
    and (p_loan is null or r.loan_type = p_loan)
    and (p_tags is null or r.tags @> p_tags)
    and (not p_recent or r.created_at >= now() - interval '30 days')
    and (p_query is null or lower(r.branch) like
         '%' || replace(replace(replace(lower(left(p_query, 80)), '!', '!!'), '%', '!%'), '_', '!_') || '%'
         escape '!');
$$;

create function public.browse_reports_v4(
  p_bank text, p_loan text, p_tags text[], p_query text, p_recent boolean, p_confirmed boolean
)
returns table (
  id uuid, created_at timestamptz, bank text, branch text, loan_type text, outcome text,
  tags text[], detail text, offered_rate numeric, limit_percent numeric,
  processing_days integer, extra_documents text[], confirmation_count bigint, confirmed_by_me boolean
)
language sql stable security invoker as $$
  select r.*, coalesce(c.confirmation_count, 0) as confirmation_count,
         coalesce(c.confirmed_by_me, false) as confirmed_by_me
  from public.filtered_reports_v4(p_bank, p_loan, p_tags, p_query, p_recent) r
  left join public.report_confirmation_counts c on c.report_id = r.id
  order by case when p_confirmed then coalesce(c.confirmation_count, 0) end desc,
           r.created_at desc, r.id
  limit 50;
$$;

create function public.branch_scorecards_v4(
  p_bank text, p_loan text, p_tags text[], p_query text, p_recent boolean
)
returns table (
  bank text, branch text, loan_type text, approved bigint, reduced bigint,
  rejected bigint, pending bigint, offered_rate double precision, limit_percent double precision,
  processing_days double precision, latest_report_at timestamptz
)
language sql stable security invoker as $$
  select r.bank, r.branch, r.loan_type,
         count(*) filter (where r.outcome = '승인'),
         count(*) filter (where r.outcome = '한도축소'),
         count(*) filter (where r.outcome = '거절'),
         count(*) filter (where r.outcome = '보류'),
         percentile_cont(0.5) within group (order by r.offered_rate::double precision),
         percentile_cont(0.5) within group (order by r.limit_percent::double precision),
         percentile_cont(0.5) within group (order by r.processing_days::double precision),
         max(r.created_at)
  from public.filtered_reports_v4(p_bank, p_loan, p_tags, p_query, p_recent) r
  group by r.bank, r.branch, r.loan_type
  order by r.bank, r.branch, r.loan_type;
$$;

revoke execute on function public.filtered_reports_v4(text,text,text[],text,boolean),
  public.browse_reports_v4(text,text,text[],text,boolean,boolean),
  public.branch_scorecards_v4(text,text,text[],text,boolean) from public;
grant execute on function public.filtered_reports_v4(text,text,text[],text,boolean),
  public.browse_reports_v4(text,text,text[],text,boolean,boolean),
  public.branch_scorecards_v4(text,text,text[],text,boolean) to anon, authenticated;

commit;
