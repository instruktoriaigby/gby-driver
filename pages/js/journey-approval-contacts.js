import { t } from '../../i18n.js';

export function initJourneyApprovalContacts(supabase, mode) {
  const panel = document.getElementById('journeyApprovalContacts');
  if (!panel) return;
  const find = id => panel.querySelector('#journeyApprovalContact' + id);
  const form = find('Form');
  const fields = find('Fields');
  const save = find('Save');
  const status = find('Status');
  const { driver, instructor, fleet, scope } = form.elements;
  let routes = new Map();
  let fleetInstructor = null;
  let instructors = [];
  let version = 0;
  const tr = key => t('trip.approvalMail.' + key);

  function populate(select, items, placeholder) {
    const previous = select.value;
    select.replaceChildren(new Option(placeholder, ''), ...items.map(item => new Option(item.name, item.id)));
    if (items.some(item => item.id === previous)) select.value = previous;
  }

  function showRoute() {
    const route = routes.get(driver.value);
    const individual = scope.value === 'driver';
    form.querySelector('[data-approval-driver]').hidden = driver.disabled = !individual;
    populate(instructor, instructors, individual ? t('trip.fleetFuel.inherit') : tr('unassigned'));
    instructor.value = (individual ? route?.instructor_id : fleetInstructor) ?? '';
    save.disabled = fields.disabled || (individual && !route);
  }

  async function load() {
    const request = ++version;
    fields.disabled = save.disabled = true;
    status.textContent = t('trip.loading');
    const { data, error } = await supabase.rpc('journey_approval_contact_routes', { p_mode: fleet.value });
    if (request !== version) return;
    if (error) {
      status.textContent = tr(error.code === 'PGRST202' ? 'migration' : 'loadError');
      return;
    }
    routes = new Map(data.drivers.map(row => [row.id, row]));
    instructors = data.instructors;
    fleetInstructor = data.fleet_instructor_id;
    populate(driver, data.drivers, tr('chooseDriver'));
    status.textContent = '';
    fields.disabled = false;
    showRoute();
  }

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const route = routes.get(driver.value);
    const individual = scope.value === 'driver';
    if (save.disabled || (individual && !route)) return;
    const request = version;
    const p_instructor = instructor.value || null;
    fields.disabled = save.disabled = true;
    const { error } = individual
      ? await supabase.rpc('journey_set_approval_instructor', { p_driver: route.id, p_instructor })
      : await supabase.rpc('journey_set_fleet_instructor', { p_mode: fleet.value, p_instructor });
    if (request !== version) return;
    if (!error) {
      if (individual) route.instructor_id = p_instructor;
      else fleetInstructor = p_instructor;
    }
    status.textContent = tr(error ? 'saveError' : 'saved');
    fields.disabled = false;
    showRoute();
  });
  panel.addEventListener('toggle', () => { if (panel.open) return load(); });
  fleet.addEventListener('change', load);
  scope.addEventListener('change', showRoute);
  driver.addEventListener('change', showRoute);
  find('Reload').addEventListener('click', load);
  fleet.value = mode === 'truck' ? 'truck' : 'car_transporter';
  panel.hidden = false;
}
