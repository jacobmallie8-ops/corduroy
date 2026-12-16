-- Find my crew and live crew updates: only members of a crew can join its
-- realtime channels. Run once in the Supabase SQL Editor, then turn off
-- "Allow public access" under Realtime settings.
create policy "crew members join crew channels"
on realtime.messages for select to authenticated
using (
  (select realtime.topic()) ~ '^(crewloc:|crew-)[A-Z0-9]{5}$'
  and public.is_crew_member(right((select realtime.topic()), 5))
);

create policy "crew members share location"
on realtime.messages for insert to authenticated
with check (
  (select realtime.topic()) ~ '^crewloc:[A-Z0-9]{5}$'
  and realtime.messages.extension in ('presence', 'broadcast')
  and public.is_crew_member(right((select realtime.topic()), 5))
);
