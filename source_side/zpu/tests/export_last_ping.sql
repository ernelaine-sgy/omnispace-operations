-- Prints the last ping as JSON for the endpoint cross-check (body text exactly as pg_net would send it).
select json_build_object('body', body_text, 'signature', headers->>'x-omnispace-signature') from net.calls order by n desc limit 1;
