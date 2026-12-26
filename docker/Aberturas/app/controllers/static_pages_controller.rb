require "ostruct"

# === STATIC PAGES CONTROLLER ===
class StaticPagesController < ApplicationController
  def home
    load_dashboard_data
  end

  private

  # === DASHBOARD DATA LOADING ===
  def load_dashboard_data
    @stock_data = load_stock_data
    @projects_data = load_projects_data
    @recent_projects = Project.order(created_at: :desc).limit(3)
  end

  def load_stock_data
    {
      glassplates: {
        total: Glassplate.count.to_i
      },
      scraps: {
        # Only scraps that physically exist in stock (available or reserved
        # by a pending optimization); a scrap a pending optimization would
        # only create once confirmed is not stock yet.
        total: Scrap.existing.count.to_i
      }
    }
  end

  # === PROJECTS DATA LOADING ===
  def load_projects_data
    {
      active_projects: Project.where(status: 'En Proceso').count,
      completed_this_month: Project.where(status: 'Terminado', updated_at: Time.current.beginning_of_month..Time.current.end_of_month).count,
      awaiting_acceptance: Project.awaiting_acceptance.count,
      without_optimization: Project.without_optimization.count
    }
  end
end
