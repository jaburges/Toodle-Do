"""Additional task fields unavailable in the generic to-do actions."""

import probatio as vol
from homeassistant.const import Platform
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers import service

from .api import DOMAIN


@callback
def async_setup_services(hass: HomeAssistant) -> None:
    service.async_register_platform_entity_service(
        hass,
        DOMAIN,
        "set_metadata",
        entity_domain=Platform.TODO,
        schema={
            vol.Required("uid"): cv.string,
            vol.Optional("priority"): vol.In(["low", "normal", "high", "urgent"]),
            vol.Optional("starred"): cv.boolean,
            vol.Optional("tags"): [cv.string],
        },
        func="async_set_metadata",
    )
