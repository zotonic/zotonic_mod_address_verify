<div class="alert alert-warning">
    <h4>{% if port == 990 %}{_ Trust this self-signed FTPS certificate? _}{% else %}{_ Trust this SFTP host key? _}{% endif %}</h4>
    <p><strong>ftp.zip-codes.com:{{ port }}</strong></p>
    <p><code>{{ fingerprint|escape }}</code></p>
    {% if port == 990 %}
        <p>{_ This certificate is self-signed and its name may differ from the server name. Accepting it trusts only this exact certificate on port 990. _}</p>
    {% endif %}
    <p>{_ Confirm the SHA256 fingerprint with ZIP-Codes.com before accepting. Your password has not been sent. _}</p>
    <div class="av-actions">
        {% button class="btn btn-primary" text=_"Accept, save and test" postback={accept_fingerprint port=port fingerprint=fingerprint} delegate=`mod_address_verify` %}
        {% button class="btn btn-default" text=_"Cancel" action={update target="address-trust" text=""} %}
    </div>
</div>
