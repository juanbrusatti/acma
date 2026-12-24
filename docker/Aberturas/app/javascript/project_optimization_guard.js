// Stage 4 protection: when editing a project whose optimization is still
// "pendiente de aceptación" (see app/models/project.rb and
// ProjectsController#update), saving a real glass change (DVH or
// glasscutting create/update/destroy) cancels that optimization. The server
// is the authority here (Project validations reject the save without
// confirmation) - this is only the UX layer that asks before submitting, so
// the user isn't surprised by the cancellation after the fact.
function glassFieldsSnapshot(form) {
  const parts = [];
  form.querySelectorAll('input, select, textarea').forEach((el) => {
    if (!el.name) return;
    if (el.name.startsWith('project[glasscuttings_attributes]') || el.name.startsWith('project[dvhs_attributes]')) {
      parts.push(`${el.name}=${el.value}`);
    }
  });
  return parts.sort().join('&');
}

export function setupOptimizationEditGuard() {
  const form = document.getElementById('project-form');
  if (!form) return;

  const warningMessage = form.dataset.pendingOptimizationWarning;
  if (!warningMessage) return; // project has no pending optimization to protect

  const confirmInput = document.getElementById('confirm-optimization-cancel-input');
  const initialSnapshot = glassFieldsSnapshot(form);

  function guardSubmit(event) {
    if (!confirmInput || confirmInput.value === '1') return; // already confirmed

    // Only prompt when a glasscutting/dvh field actually changed (added,
    // removed or edited) relative to what the form loaded with.
    if (glassFieldsSnapshot(form) === initialSnapshot) return;

    event.preventDefault();

    if (window.confirm(warningMessage)) {
      confirmInput.value = '1';
      form.removeEventListener('submit', guardSubmit);
      if (form.requestSubmit) {
        form.requestSubmit();
      } else {
        form.submit();
      }
    }
  }

  form.addEventListener('submit', guardSubmit);
}

document.addEventListener('turbo:load', setupOptimizationEditGuard);
