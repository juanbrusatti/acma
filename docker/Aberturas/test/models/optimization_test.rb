require 'test_helper'

class OptimizationTest < ActiveSupport::TestCase
  test "status must be one of the known values" do
    optimization = Optimization.new(status: "invalido")
    assert_not optimization.valid?
    assert_includes optimization.errors[:status], "debe ser uno de: invalido"
  end

  test "accepts all defined statuses" do
    Optimization::STATUSES.each do |status|
      optimization = Optimization.new(status: status)
      assert optimization.valid?, "#{status} debería ser válido. Errores: #{optimization.errors.full_messages.join(', ')}"
    end
  end

  test "status cannot be blank" do
    optimization = Optimization.new(status: nil)
    assert_not optimization.valid?
    assert_includes optimization.errors[:status], "no puede estar en blanco"
  end

  test "pending and confirmed scopes filter by status" do
    pending = Optimization.create!(status: "pendiente")
    confirmed = Optimization.create!(status: "confirmada")
    cancelled = Optimization.create!(status: "cancelada")

    assert_includes Optimization.pending, pending
    assert_not_includes Optimization.pending, confirmed
    assert_not_includes Optimization.pending, cancelled

    assert_includes Optimization.confirmed, confirmed
    assert_not_includes Optimization.confirmed, pending
  end

  test "without_zip does not load plans_zip" do
    optimization = Optimization.create!(status: "pendiente", plans_zip: "fake zip bytes")

    loaded = Optimization.without_zip.find(optimization.id)

    assert_not loaded.has_attribute?(:plans_zip)
  end

  test "destroying an optimization nullifies its projects' optimization_id" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(
      name: "Proyecto con optimización",
      phone: "123456789",
      status: Project::AWAITING_ACCEPTANCE,
      optimization_id: optimization.id
    )

    optimization.destroy!

    assert_nil project.reload.optimization_id
  end
end
