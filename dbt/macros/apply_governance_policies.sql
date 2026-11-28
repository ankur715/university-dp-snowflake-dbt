{#
    Post-hook for marts: re-attach Snowflake masking and row access policies after every rebuild
    (CREATE OR REPLACE TABLE drops them). Policies are owned by NF_GOVERNANCE, not dbt; dbt only
    holds APPLY (snowflake/02_masking.sql).

    Declare in YAML:
      models:
        - name: dim_student
          config:
            meta:
              row_access_policy: {policy: rap_department_scope, column: program_department_id}
          columns:
            - name: email
              config:
                meta: {masking_policy: mp_email}

    Disable with --vars '{apply_governance: false}' (e.g. in a CI schema).
#}
{% macro apply_governance_policies() %}
    {% if execute and var('apply_governance', true) and model.resource_type == 'model' %}
        {% set gov = var('governance_schema', 'NF_GOVERNANCE.POLICIES') %}
        {% set model_meta = model.config.get('meta', {}) or {} %}

        {% for name, col in model.columns.items() %}
            {% set col_meta = col.get('meta', {}) or {} %}
            {% set cfg_meta = (col.get('config', {}) or {}).get('meta', {}) or {} %}
            {% set policy = col_meta.get('masking_policy') or cfg_meta.get('masking_policy') %}
            {% if policy %}
                {% do run_query('alter table ' ~ this ~ ' modify column ' ~ name
                                ~ ' set masking policy ' ~ gov ~ '.' ~ policy ~ ' force') %}
                {% do log('masking policy ' ~ policy ~ ' -> ' ~ this ~ '.' ~ name) %}
            {% endif %}
        {% endfor %}

        {# dbt >= 1.10 exposes custom meta via config.meta_get (avoids a deprecation warning) #}
        {% if config.meta_get is defined %}
            {% set rap = config.meta_get('row_access_policy') %}
        {% else %}
            {% set rap = model_meta.get('row_access_policy') %}
        {% endif %}
        {% if rap %}
            {% do run_query('alter table ' ~ this ~ ' add row access policy ' ~ gov ~ '.'
                            ~ rap['policy'] ~ ' on (' ~ rap['column'] ~ ')') %}
            {% do log('row access policy ' ~ rap['policy'] ~ ' -> ' ~ this) %}
        {% endif %}
    {% endif %}
    select 1 as governance_policies_applied
{% endmacro %}
