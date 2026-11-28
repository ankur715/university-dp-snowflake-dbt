{#
    CI schema cleanup (run-operation). Drops every schema starting with `prefix` (a closed PR's
    ci_pr_<n>_*), plus, when older_than_days is set, any ci_pr_* schema older than that (PRs
    abandoned without closing, cancelled runs).

      dbt run-operation drop_ci_schemas --args '{prefix: ci_pr_12, older_than_days: 7}'

    Guard rail: refuses to touch anything that doesn't start with ci_pr_, so a typo can never
    drop staging / marts / snapshots.
#}
{% macro drop_ci_schemas(prefix, older_than_days=none) %}
    {% if not (prefix | lower).startswith('ci_pr_') %}
        {{ exceptions.raise_compiler_error("drop_ci_schemas: prefix must start with ci_pr_, got '" ~ prefix ~ "'") }}
    {% endif %}
    {% set where %}
        schema_name ilike '{{ prefix }}%'
        {% if older_than_days %}
            or (schema_name ilike 'ci\\_pr\\_%' escape '\\'
                and created < dateadd('day', -{{ older_than_days | int }}, current_timestamp()))
        {% endif %}
    {% endset %}
    {% set rows = run_query("select schema_name from " ~ target.database ~ ".information_schema.schemata where " ~ where) %}
    {% if rows | length == 0 %}
        {% do log('drop_ci_schemas: nothing to drop for ' ~ prefix, info=true) %}
    {% endif %}
    {% for row in rows %}
        {% if (row[0] | lower).startswith('ci_pr_') %}
            {% do run_query('drop schema if exists ' ~ target.database ~ '.' ~ row[0] ~ ' cascade') %}
            {% do log('drop_ci_schemas: dropped ' ~ target.database ~ '.' ~ row[0], info=true) %}
        {% endif %}
    {% endfor %}
{% endmacro %}
