{#
    on-run-end: give the reporter roles usage on the marts schema built in this run (prod only).
    Table-level SELECT comes from the `+grants` config on marts, so reporters can see marts but
    not staging / intermediate / snapshots. Row-level scope and masking are enforced by the
    Snowflake policies (macros/apply_governance_policies.sql).
#}
{% macro grant_reporter_usage(schemas) %}
    {% if execute and target.name == 'prod' %}
        {% for schema in schemas if schema | lower == 'marts' %}
            {% for role in var('reporter_roles', ['nf_reporter', 'nf_reporter_soe']) %}
                {% do run_query('grant usage on schema ' ~ target.database ~ '.' ~ schema ~ ' to role ' ~ role) %}
            {% endfor %}
            {% do log('granted usage on ' ~ target.database ~ '.' ~ schema ~ ' to reporter roles', info=true) %}
        {% endfor %}
    {% endif %}
    select 1 as grant_reporter_usage_done
{% endmacro %}
