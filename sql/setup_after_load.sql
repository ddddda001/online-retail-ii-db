\set ON_ERROR_STOP on
\ir views.sql
REFRESH MATERIALIZED VIEW retail.customer_analytics;
\ir triggers_functions.sql
\ir roles.sql
