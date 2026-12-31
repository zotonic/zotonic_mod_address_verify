{% with m.address_verify.status as status %}
    {% if status.can_manage and status.fetch_progress and not message %}
        {% with status.fetch_progress as progress %}
            <div class="av-fetch-status alert alert-info">
                <div class="av-progress-heading">
                    <strong>
                        {% if progress.phase == `download` %}{_ Downloading _}
                        {% elseif progress.phase == `checking` %}{_ Checking downloaded files _}
                        {% elseif progress.phase == `preparing` %}{_ Preparing the import _}
                        {% elseif progress.phase == `cloning` %}{_ Copying the active dataset for updates _}
                        {% elseif progress.phase == `indexing` %}{_ Indexing update keys _}
                        {% elseif progress.phase == `finalizing` %}{_ Building indexes and validating the release _}
                        {% else %}{_ Importing _}{% endif %}
                        {% if progress.state %} · {{ progress.state|escape }}{% endif %}
                    </strong>
                    {% if progress.total > 0 %}
                        <span>{{ progress.done }} / {{ progress.total }} {_ files completed _}</span>
                    {% endif %}
                </div>
                {% if progress.name %}<div class="av-progress-file">{{ progress.name|escape }}</div>{% endif %}
                {% if progress.total_bytes %}
                    <progress value="{{ progress.bytes }}" max="{{ progress.total_bytes }}" aria-label="{_ Downloaded bytes _}"></progress>
                    <div class="av-progress-heading av-transfer-stats">
                        <span>{{ progress.mb }} / {{ progress.total_mb }} MB</span>
                        {% if progress.mb_per_second %}<span>{{ progress.mb_per_second }} MB/s</span>{% endif %}
                        <span>{_ Download time left _} {% if progress.eta %}≈ {{ progress.eta }}{% else %}—{% endif %}</span>
                    </div>
                {% elseif progress.total > 0 %}
                    <progress value="{{ progress.done }}" max="{{ progress.total }}" aria-label="{_ Files completed _}"></progress>
                {% endif %}
            </div>
        {% endwith %}
    {% elseif status.can_manage and (message or status.fetch_status) %}
        {% with level|default:status.fetch_state as state %}
            <div class="av-fetch-status alert {% if state == `error` %}alert-danger{% elseif state == `ready` or (state == `ok` and status.zip4_unavailable) %}alert-warning{% elseif state == `ok` %}alert-success{% else %}alert-info{% endif %}">
                {% if state == `error` %}
                    <strong>{_ Error _}</strong>
                {% elseif state == `ready` %}
                    <strong>{_ Review required _}</strong>
                {% elseif state == `ok` and status.zip4_unavailable %}
                    <strong>{_ ZIP/city only _}</strong>
                {% elseif state == `running` %}
                    <strong>{_ In progress _}</strong>
                {% endif %}
                {{ message|default:status.fetch_status|escape }}
            </div>
        {% endwith %}
    {% endif %}
{% endwith %}
