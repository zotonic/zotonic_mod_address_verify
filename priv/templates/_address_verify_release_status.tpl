{% if release.is_active %}<span class="av-badge av-badge-success">{_ Active _}</span>
{% elseif release.is_rollback %}<span class="av-badge av-badge-info">{_ Rollback available _}</span>
{% elseif release.status == "ready" %}<span class="av-badge av-badge-success">{_ Ready _}</span>
{% elseif release.status == "importing" %}<span class="av-badge av-badge-info">{_ Importing _}</span>
{% elseif release.status == "queued" %}<span class="av-badge av-badge-info">{_ Queued _}</span>
{% elseif release.status == "failed" %}<span class="av-badge av-badge-warning">{_ Import failed _}</span>
{% else %}<span class="av-badge">{_ Draft _}</span>{% endif %}
