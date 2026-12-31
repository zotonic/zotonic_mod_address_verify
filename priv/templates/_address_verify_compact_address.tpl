<strong>{{ address.street_1|escape }}{% if address.street_2 %}, {{ address.street_2|escape }}{% endif %}</strong>,
{{ address.city|escape }}, {{ address.state|escape }} <span class="av-postcode">{{ address.postcode|escape }}</span>
