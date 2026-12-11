<section class="widget av-panel" aria-labelledby="av-update-health-title">
    <div class="av-section-heading">
        <h3 id="av-update-health-title">{_ Automatic updates _}</h3>
        <span class="av-badge">{% if status.updates_enabled %}{_ Enabled _}{% else %}{_ Disabled _}{% endif %}</span>
    </div>
    <p role="status">
        {% if status.updates_health == `disabled` %}{_ Automatic downloads are disabled. _}
        {% elseif status.updates_health == `not_configured` %}{_ Setup needed: the download connection is not configured. _}
        {% elseif status.updates_health == `error` %}{_ Attention needed: the latest download or connection check failed. _}
        {% elseif status.updates_health == `running` %}{_ An update is in progress. _}
        {% elseif status.updates_health == `up_to_date` %}{_ Updates are working: the expected monthly release has been downloaded and the active data is up to date. _}
        {% elseif status.updates_health == `awaiting_activation` %}{_ Download succeeded; the new release is waiting for activation. _}
        {% elseif status.updates_health == `pending` %}{_ Waiting for the monthly update window, which starts on the 5th (UTC). _}
        {% else %}{_ Attention needed: no successful download of the expected monthly release has been recorded. _}{% endif %}
    </p>
    <p class="av-note"><strong>{_ Last successful update: _}</strong>
        {% if status.last_success %}{{ status.last_success|to_integer|to_date|date:"Y-m-d H:i T" }}
        {% else %}{_ No successful update time recorded yet. _}{% endif %}
    </p>
    <p class="av-note"><strong>{_ Next scheduled update: _}</strong>
        {% if status.next_update == `disabled` %}{_ Not scheduled — automatic updates are disabled. _}
        {% elseif status.next_update %}{{ status.next_update|date:"Y-m-d H:i T" }}
        {% else %}{_ No scheduled job is queued. _}{% endif %}
    </p>
    {% if status.updates_enabled %}<p class="av-note">{_ Updates are scheduled at 02:00 UTC on the 5th, with daily retries at 02:00 UTC. Execution can be delayed while the site is offline or busy. A successful import may still need activation. _}</p>{% endif %}
    {% if status.last_release %}<p class="av-note">{_ Last successfully imported month: _} {{ status.last_release|escape }}</p>{% endif %}
    {% if status.last_fetch %}<p class="av-note">{_ Last check or activity: _} {{ status.last_fetch|to_integer|to_date|date:"Y-m-d H:i T" }}</p>{% endif %}
</section>
