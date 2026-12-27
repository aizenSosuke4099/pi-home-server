// In alto: CPU, memoria, disco e temperatura aprono Netdata, il meteo apre le previsioni.
document.addEventListener("click", (e) => {
  const netdata = document.querySelector('a.service-title-text[href*="//netdata."]');
  const dove = e.target.closest(".information-widget-resource")
    ? netdata && new URL(netdata.href).origin
    : e.target.closest(".information-widget-openmeteo") && "https://www.3bmeteo.com/meteo/villafranca+di+verona";
  if (dove) window.open(dove, "_blank", "noreferrer");
});
