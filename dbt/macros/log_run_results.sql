{#
    on-run-end: append one row per executed node to <db>.<observability schema>.DBT_RUN_LOG.
    Gives a queryable run history in Snowflake (status, duration, rows, failures), independent of
    dbt Cloud's UI retention. Schema follows generate_schema_name: prod OBSERVABILITY, dev
    <target_schema>_observability.
#}
{% macro log_run_results(results) %}
    {% if execute and results | length > 0 %}
        {% set schema = generate_schema_name('observability', none) | trim %}
        {% set tbl = target.database ~ '.' ~ schema ~ '.dbt_run_log' %}
        {% do run_query('create schema if not exists ' ~ target.database ~ '.' ~ schema) %}
        {% do run_query('create table if not exists ' ~ tbl ~ ' (
            invocation_id   varchar,
            run_started_at  timestamp_tz,
            target_name     varchar,
            command         varchar,
            unique_id       varchar,
            resource_type   varchar,
            status          varchar,
            failures        number,
            rows_affected   number,
            execution_time  float,
            message         varchar,
            logged_at       timestamp_tz default current_timestamp()
        )') %}
        {% set rows = [] %}
        {% for r in results %}
            {% set msg = (r.message or '') | string | replace("'", "''") %}
            {% set rows_affected = (r.adapter_response or {}).get('rows_affected') %}
            {% do rows.append("('" ~ invocation_id ~ "', '" ~ run_started_at ~ "', '" ~ target.name
                ~ "', '" ~ (flags.WHICH or '') ~ "', '" ~ r.node.unique_id ~ "', '" ~ r.node.resource_type
                ~ "', '" ~ r.status ~ "', " ~ (r.failures if r.failures is not none else 'null')
                ~ ", " ~ (rows_affected if rows_affected is not none else 'null')
                ~ ", " ~ (r.execution_time or 0) ~ ", '" ~ msg[:500] ~ "')") %}
        {% endfor %}
        {% do run_query('insert into ' ~ tbl ~ ' (invocation_id, run_started_at, target_name, command,
            unique_id, resource_type, status, failures, rows_affected, execution_time, message)
            values ' ~ rows | join(',\n')) %}
        {% do log('logged ' ~ rows | length ~ ' results to ' ~ tbl, info=true) %}
    {% endif %}
    select 1 as run_results_logged
{% endmacro %}
