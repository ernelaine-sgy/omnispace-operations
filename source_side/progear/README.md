# ProGear PH Sports Center store patches

## Patch 050 (masked customer names)

ProGear already sends an opaque customer code (`PSG-CUST-` plus the customer id). Patch 050 adds the customer's name,
masked in the store's own database before it leaves: the first letter of each word, then one star per remaining letter
(at most nine), at most five words, for example `E******** S*`. The real name, e-mail, phone and address never leave the
store. Needs OmniSpace database update 62.

Who runs it: ProGear's database owner, in the store's own Supabase project.

1. Run `050_progear_masked_customer_names.sql` in the store's SQL editor (one transaction).
2. OmniSpace re-reads ProGear's order lines once (warehouse-sync, command `replay`), so earlier lines get the name.
3. Undo: `050_progear_masked_customer_names_rollback.sql`.

Test locally: `createdb psg050 && cd tests && psql -v ON_ERROR_STOP=1 -d psg050 -f test_050.sql` (10 checks).

Today ProGear's database has 2 customers with names. The 80 customers in OmniSpace's ProGear history came from the
history package, which has no names, so they keep showing without one.
