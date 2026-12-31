{% if m.acl.is_allowed.use.mod_address_verify %}
<div class="av-result-content">
    <span class="av-eyebrow">{_ Check result _}</span>
    <h4>{% if result.status == `zip_city_match` %}{_ ZIP code, city and state match. Street not checked. _}
        {% elseif result.status == `matched` %}{_ Address matches _}
        {% elseif result.status == `suggested` %}{_ Suggested correction _}
        {% elseif result.status == `ambiguous` %}{_ More than one possibility _}
        {% elseif result.status == `incomplete` %}{_ Details need review _}
        {% elseif result.status == `not_found` %}{_ No matching address _}
        {% elseif result.status == `unsupported_country` %}{_ US addresses only _}
        {% else %}{_ Check unavailable _}{% endif %}</h4>
    {% if result.match_level == "zip_city" %}<span class="av-badge">{_ ZIP/city only _}</span>
    {% elseif result.can_apply %}<span class="av-badge av-badge-success">{_ ZIP+4 range match _}</span>
    {% else %}<p class="av-muted">{% if result.status == `unavailable` %}{_ Check that a dataset is active and try again. _}{% else %}{_ Review the address and any apartment or unit number before continuing. _}{% endif %}</p>{% endif %}
    {% if result.suggested %}
        <address class="av-suggested-address"><strong>{{ result.suggested.street_1|escape }}</strong>{% if result.suggested.street_2 %}<br>{{ result.suggested.street_2|escape }}{% endif %}<br>{{ result.suggested.city|escape }}, {{ result.suggested.state|escape }} {{ result.suggested.postcode|escape }}</address>
    {% endif %}
    {% if result.changes %}<div class="av-changes"><h5>{_ Changes _}</h5>{% for change in result.changes %}<div class="av-change"><span class="av-muted">{% include "_address_verify_field_label.tpl" field=change.field %}</span><div><span class="av-muted">{{ change.from|default:"—"|escape }}</span> <span aria-label="{_ changed to _}">→</span> <strong>{{ change.to|escape }}</strong></div></div>{% endfor %}</div>{% endif %}
    {% for warning in result.warnings %}<p class="av-warning">{% if warning == `missing_unit` %}{_ An apartment or unit number is required. _}{% elseif warning == `unit_not_verified` %}{_ The apartment or unit could not be verified. _}{% elseif warning == `conflicting_units` %}{_ The street and apartment fields contain different unit numbers. _}{% elseif warning == `urbanization_requires_review` %}{_ The urbanization needs manual review. _}{% else %}{_ This address needs manual review. _}{% endif %}</p>{% endfor %}
    {% if result.status == `ambiguous` and result.candidates %}<h5>{_ Possible matches _}</h5><ul class="av-candidates">{% for candidate in result.candidates %}<li>{{ candidate.address.street_1|escape }}, {{ candidate.address.city|escape }} {{ candidate.address.state|escape }} {{ candidate.address.postcode|escape }}</li>{% endfor %}</ul>{% endif %}
    {% if result.dataset %}<p class="av-note av-result-source">{_ Dataset: _} {{ result.dataset.label|escape }}</p>{% endif %}
</div>
{% endif %}
