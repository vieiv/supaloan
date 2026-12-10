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
