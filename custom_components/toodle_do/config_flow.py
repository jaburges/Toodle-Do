"""Connect a server and explicitly opt lists into Home Assistant."""

from typing import Any

import probatio as vol
from homeassistant.config_entries import ConfigEntry, ConfigFlow, ConfigFlowResult
from homeassistant.const import CONF_TOKEN, CONF_URL
from homeassistant.exceptions import ConfigEntryAuthFailed, HomeAssistantError
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.aiohttp_client import async_get_clientsession

from .api import CONF_LIST_IDS, DOMAIN, ToodleClient, normalize_url


class ToodleFlow(ConfigFlow, domain=DOMAIN):
    VERSION = 1
    _entry: ConfigEntry | None = None
    _choices: dict[str, str]
    _url: str
    _token: str

    async def async_step_user(self, user_input: dict[str, Any] | None = None) -> ConfigFlowResult:
        errors = {}
        if user_input is not None:
            try:
                self._url = normalize_url(user_input[CONF_URL])
            except ValueError:
                errors[CONF_URL] = "invalid_url"
            else:
                await self.async_set_unique_id(self._url)
                self._abort_if_unique_id_configured()
                if error := await self._connect(user_input[CONF_TOKEN]):
                    errors["base"] = error
                else:
                    return await self.async_step_lists()
        return self.async_show_form(
            step_id="user",
            data_schema=vol.Schema(
                {vol.Required(CONF_URL): str, vol.Required(vol.Secret(CONF_TOKEN)): str}
            ),
            errors=errors,
        )

    async def _connect(self, token: str) -> str | None:
        self._token = token.strip()
        if not self._token or not self._token.isprintable():
            return "invalid_auth"
        client = ToodleClient(async_get_clientsession(self.hass), self._url, self._token)
        try:
            self._choices = await client.lists()
        except ConfigEntryAuthFailed:
            return "invalid_auth"
        except HomeAssistantError:
            return "cannot_connect"
        return None

    async def async_step_reconfigure(self, user_input=None) -> ConfigFlowResult:
        self._entry = self._get_reconfigure_entry()
        self._url = self._entry.data[CONF_URL]
        if error := await self._connect(self._entry.data[CONF_TOKEN]):
            return self.async_abort(reason=error)
        return await self.async_step_lists()

    async def async_step_reauth(self, entry_data) -> ConfigFlowResult:
        self._entry = self._get_reauth_entry()
        self._url = self._entry.data[CONF_URL]
        return await self.async_step_reauth_confirm()

    async def async_step_reauth_confirm(self, user_input=None) -> ConfigFlowResult:
        errors = {}
        if user_input is not None:
            if error := await self._connect(user_input[CONF_TOKEN]):
                errors["base"] = error
            else:
                return await self.async_step_lists()
        return self.async_show_form(
            step_id="reauth_confirm",
            data_schema=vol.Schema({vol.Required(vol.Secret(CONF_TOKEN)): str}),
            errors=errors,
        )

    async def async_step_lists(self, user_input=None) -> ConfigFlowResult:
        if not self._choices:
            return self.async_abort(reason="no_lists")
        errors = {}
        if user_input is not None:
            selected = list(dict.fromkeys(user_input[CONF_LIST_IDS]))
            if selected and all(key in self._choices for key in selected):
                data = {CONF_URL: self._url, CONF_TOKEN: self._token, CONF_LIST_IDS: selected}
                if self._entry is not None:
                    return self.async_update_reload_and_abort(self._entry, data=data)
                return self.async_create_entry(title=self._url, data=data)
            errors[CONF_LIST_IDS] = "select_lists"
        previous = self._entry.data[CONF_LIST_IDS] if self._entry else []
        defaults = [key for key in previous if key in self._choices]
        return self.async_show_form(
            step_id="lists",
            data_schema=vol.Schema(
                {vol.Required(CONF_LIST_IDS, default=defaults): cv.multi_select(self._choices)}
            ),
            errors=errors,
        )
