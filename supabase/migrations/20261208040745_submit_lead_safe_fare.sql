do $$
declare d text;
begin
  select pg_get_functiondef('public.submit_lead(jsonb)'::regprocedure) into d;
  d := replace(d, $q$nullif(p->>'est_fare', '')::numeric$q$, $q$nullif(regexp_replace(coalesce(p->>'est_fare', ''), '[^0-9.]', '', 'g'), '')::numeric$q$);
  execute d;
end $$;;
