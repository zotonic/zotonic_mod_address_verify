{% if candidates %}
    <h5>{_ Possible matches _}</h5>
    <ol class="av-candidates">
        {% for candidate in candidates %}
            <li>{% include "_address_verify_compact_address.tpl" address=candidate.address %}</li>
        {% endfor %}
    </ol>
{% endif %}
