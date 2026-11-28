{#
    on-run-end: give NF_REPORTER usage on the marts schema(s) built in this run (prod only).
    Table-level SELECT comes from the `+grants` config on marts, so reporters can see marts but
    not staging / intermediate / snapshots.
#}
{% macro grant_reporter_usage(schemas) %}
    {% if execute and target.name == 'prod' %}
        {% for schema in schemas if schema | lower == 'marts' %}
            {% do run_query('grant usage on schema ' ~ target.database ~ '.' ~ schema ~ ' to role nf_reporter') %}
            {% do log('granted usage on ' ~ target.database ~ '.' ~ schema ~ ' to nf_reporter', info=true) %}
        {% endfor %}
    {% endif %}
    select 1 as grant_reporter_usage_done
{% endmacro %}
