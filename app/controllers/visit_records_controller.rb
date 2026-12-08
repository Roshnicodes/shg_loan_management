require "csv"

class VisitRecordsController < ApplicationController
  VISIT_INDEX_PARAMS = %i[
    page q date_from date_to assistant_id dc_id crp_id
    state_id district_id block_id village_id shg_id approval_status month
  ].freeze

  helper_method :can_filter_visit_state_district_crp?

  before_action :authenticate_user!
  before_action -> { restore_persistent_index_params(:visit_records_index_params, :visit_records_path, VISIT_INDEX_PARAMS) }, only: :index
  before_action :set_visit_record, only: %i[show edit update destroy disable approve return_for_correction reject]
  before_action :require_create_permission!, only: %i[new create]
  before_action :require_visit_manage_permission!, only: %i[edit update destroy disable]
  before_action :require_visit_approval_permission!, only: %i[approve return_for_correction reject]
  before_action :require_bulk_delete_permission!, only: %i[destroy disable bulk_destroy bulk_disable]

  def index
    set_filter_options
    @visit_records = paginate_relation(filtered_visit_records.order(visit_date: :desc, created_at: :desc))
  end

  # Month-wise number of visits made by each CRP and District Coordinator,
  # following the page filters. Every visit counts (not one per member).
  def report_export
    visits = filtered_visit_records(include_attachments: false, one_per_member: false).except(:includes, :preload, :order)
    counts = visits.group(:created_by_id, Arel.sql("DATE_TRUNC('month', visit_records.visit_date)::date")).count("DISTINCT visit_records.id")
    months = counts.keys.map(&:last).compact.uniq.sort
    months = (months.first..months.last).select { |date| date.day == 1 } if months.any?
    users = User.includes(:user_type).where(id: counts.keys.map(&:first).compact.uniq).index_by(&:id)

    rows = users.values.map do |user|
      role = if user.crp? then "CRP" elsif user.district_coordinator? then "DC" else user.user_type&.name.to_s end
      per_month = months.map { |month| counts[[ user.id, month ]].to_i }
      [ role, user, per_month ]
    end
    role_order = { "CRP" => 0, "DC" => 1 }
    rows.sort_by! { |role, user, _| [ role_order.fetch(role, 2), role, user.name.to_s.downcase ] }

    stream_csv("visit-report-#{Date.current}.csv") do |stream|
      stream << CSV.generate_line([ "Role", "Name", "Login ID", "Districts" ] + months.map { |month| month.strftime("%b %Y") } + [ "Total Visits" ])
      rows.group_by(&:first).each do |role, role_rows|
        role_rows.each do |_, user, per_month|
          stream << CSV.generate_line([ role, user.name, user.login_id, user.office_district_names.join(", ") ] + per_month + [ per_month.sum ])
        end
        totals = months.each_index.map { |index| role_rows.sum { |row| row.last[index] } }
        stream << CSV.generate_line([ role, "Total #{role}", nil, nil ] + totals + [ totals.sum ])
      end
    end
  end

  def export
    stream_visits_csv(filtered_visit_records(include_attachments: false).includes(shg_member: :activity).order(visit_date: :desc, created_at: :desc))
  end

  def show; end

  def new
    @visit_record = VisitRecord.new(visit_date: Date.current)
  end

  def create
    @visit_record = VisitRecord.new(visit_record_params)
    @visit_record.created_by = current_user

    if @visit_record.valid? && (existing_visit = duplicate_visit_for(@visit_record))
      existing_visit.merge_submission!(@visit_record, current_user)
      attach_duplicate_photo(existing_visit, @visit_record)
      return redirect_to visit_records_return_path, notice: "Visit entry updated successfully as #{existing_visit.visit_label}."
    end

    if @visit_record.save
      redirect_to visit_records_return_path, notice: "Visit entry saved successfully."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit; end

  def update
    if @visit_record.update(visit_record_params)
      redirect_to visit_records_return_path, notice: "Visit entry updated successfully."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    disable
  end

  def bulk_destroy
    bulk_disable
  end

  def disable
    @visit_record.update_columns(active: false, updated_at: Time.current)
    redirect_to visit_records_return_path, notice: "Visit entry disabled successfully."
  end

  def bulk_disable
    result = disable_records(filtered_visit_records, params[:ids])
    redirect_to visit_records_return_path, notice: "Visits disabled: #{result[:disabled]}, skipped: #{result[:skipped]}."
  end

  def approve
    return redirect_to(visit_records_return_path, alert: "This visit is not pending at your approval level.") unless @visit_record.approvable_by?(current_user)
    if current_user.district_coordinator? && !@visit_record.dc_approval_month_closed?
      return redirect_to(visit_records_return_path, alert: "Visits of #{@visit_record.visit_date.strftime('%B %Y')} can be approved from #{@visit_record.dc_approval_opens_on.strftime('%d/%m/%Y')}, after the month closes.")
    end

    @visit_record.approve!(current_user)
    redirect_to visit_records_return_path, notice: @visit_record.approved? ? "Visit approved successfully." : "Visit sent to Assistant Admin approval."
  end

  def return_for_correction
    return redirect_to(visit_records_return_path, alert: "This visit is not pending at your approval level.") unless @visit_record.returnable_by?(current_user)

    @visit_record.return_for_correction!(current_user, params[:approval_remarks])
    redirect_to visit_records_return_path, notice: "Visit returned for correction."
  end

  def reject
    return redirect_to(visit_records_return_path, alert: "This visit is not pending at your approval level.") unless @visit_record.rejectable_by?(current_user)

    @visit_record.reject!(current_user, params[:approval_remarks])
    redirect_to visit_records_return_path, notice: "Visit rejected successfully."
  end

  private

  def set_filter_options
    if can_filter_visit_state_district_crp?
      @crps = limited_user_filter_records(filter_crps, filter_param_values(:crp_id))
      @district_coordinators = limited_user_filter_records(filter_district_coordinators, filter_param_values(:dc_id))
      @assistant_admins = limited_user_filter_records(users_with_role_codes("ASSIST_ADMIN", "ASSISTANT_ADMIN"), filter_param_values(:assistant_id))
      @states = filter_states
      @districts = limited_filter_records(filter_districts_for_params, filter_param_values(:district_id))
    end

    @blocks = limited_filter_records(filter_blocks_for_params, filter_param_values(:block_id))
    @villages = limited_filter_records(filter_villages_for_params, filter_param_values(:village_id))
    @shgs = limited_filter_records(visit_filter_shgs, filter_param_values(:shg_id))
  end

  def filtered_visit_records(include_attachments: true, one_per_member: true)
    visits = visible_visit_records.where(active: true)
      .includes(:product, :created_by, :dc_approved_by, :assistant_approved_by, shg_member: :activity, shg: [ :state, :district, :block, :village ])
    visits = visits.with_attached_photo if include_attachments

    visits = apply_month_filter(visits)
    visits = visits.where(visit_date: params[:date_from]..) if params[:date_from].present?
    visits = visits.where(visit_date: ..params[:date_to]) if params[:date_to].present?
    if can_filter_visit_state_district_crp?
      state_ids = filter_param_ids(:state_id)
      district_ids = filter_param_ids(:district_id)
      crp_ids = filter_param_ids(:crp_id)
      dc_ids = filter_param_ids(:dc_id)
      assistant_ids = filter_param_ids(:assistant_id)
      visits = visits.joins(:shg).where(shgs: { state_id: state_ids }) if state_ids.present?
      visits = visits.joins(:shg).where(shgs: { district_id: district_ids }) if district_ids.present?
      visits = visits.where(created_by_id: crp_ids) if crp_ids.present?
      visits = apply_users_office_scope_to_joined_shgs(visits, User.includes(:user_type).where(id: dc_ids)) if dc_ids.present? && can_filter_dc?
      visits = visits.where("visit_records.assistant_approved_by_id IN (:ids) OR visit_records.created_by_id IN (:ids)", ids: assistant_ids) if assistant_ids.present? && can_filter_assistant?
    end
    block_ids = filter_param_ids(:block_id)
    village_ids = filter_param_ids(:village_id)
    shg_ids = filter_param_ids(:shg_id)
    approval_statuses = filter_param_values(:approval_status) & VisitRecord::APPROVAL_STATUSES
    visits = visits.joins(:shg).where(shgs: { block_id: block_ids }) if block_ids.present?
    visits = visits.joins(:shg).where(shgs: { village_id: village_ids }) if village_ids.present?
    visits = visits.where(shg_id: shg_ids) if shg_ids.present?
    visits = visits.where(approval_status: approval_statuses) if approval_statuses.present?
    visits = search_visits(visits)
    one_per_member ? deduplicate_visits_by_member(visits) : visits
  end

  def search_visits(visits)
    query = params[:q].to_s.strip
    return visits if query.blank?

    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.downcase)}%"
    visits.left_joins(:shg_member, :product, :created_by, shg: [ :state, :district, :block, :village ])
      .where(
        [
          "CAST(visit_records.id AS TEXT) ILIKE :query",
          "CAST(visit_records.visit_date AS TEXT) ILIKE :query",
          "LOWER(visit_records.purpose) LIKE :query",
          "LOWER(visit_records.observations) LIKE :query",
          "LOWER(visit_records.approval_status) LIKE :query",
          "LOWER(shgs.name) LIKE :query",
          "LOWER(shg_members.name) LIKE :query",
          "LOWER(shg_members.loan_no) LIKE :query",
          "LOWER(products.name) LIKE :query",
          "LOWER(products.code) LIKE :query",
          "LOWER(states.name) LIKE :query",
          "LOWER(districts.name) LIKE :query",
          "LOWER(blocks.name) LIKE :query",
          "LOWER(villages.name) LIKE :query",
          "LOWER(users.name) LIKE :query",
          "LOWER(users.login_id) LIKE :query"
        ].join(" OR "),
        query: pattern
      ).distinct
  end

  def apply_month_filter(visits)
    return visits unless params[:month].present?

    date = Date.strptime(params[:month], "%Y-%m")
    visits.where(visit_date: date.beginning_of_month..date.end_of_month)
  rescue Date::Error
    visits
  end

  def can_filter_visit_state_district_crp?
    current_user&.admin? || current_user&.assistant_admin? || readonly_admin?
  end

  def visit_filter_option_scope
    visible_visit_records.joins(:shg)
  end

  def visit_filter_crps
    crp_ids = filter_crps.map(&:id) & visit_filter_option_scope.distinct.pluck(:created_by_id)
    limited_filter_records(User.where(id: crp_ids).includes(:user_type).order(:name), params[:crp_id])
  end

  def visit_filter_shgs
    shgs = visible_shgs
    state_ids = filter_param_ids(:state_id)
    district_ids = filter_param_ids(:district_id)
    block_ids = filter_param_ids(:block_id)
    village_ids = filter_param_ids(:village_id)
    shgs = shgs.where(state_id: state_ids) if state_ids.present?
    shgs = shgs.where(district_id: district_ids) if district_ids.present?
    shgs = shgs.where(block_id: block_ids) if block_ids.present?
    shgs = shgs.where(village_id: village_ids) if village_ids.present?
    shgs.order(:name)
  end

  def can_filter_dc?
    current_user&.assistant_admin? || current_user&.admin? || readonly_admin?
  end

  def can_filter_assistant?
    current_user&.admin? || readonly_admin?
  end

  def stream_visits_csv(visits)
    stream_csv("visit-records-#{Date.current}.csv") do |stream|
      stream << CSV.generate_line([
        "Visit Date", "Visit No.", "State", "District", "Block", "Village", "SHG", "Member", "Spouse/Father Name", "Loan No",
        "Work/Activity", "Mobile", "Office Location", "Borrower Short Address", "Product", "Purpose", "Observations", "Approval",
        "Created By", "DC Approval", "Assistant Approval", "Remarks"
      ])

      visits.reorder(nil).find_each(batch_size: 1_000) do |visit|
        stream << CSV.generate_line([
          visit.visit_date,
          visit.visit_label,
          visit.shg.state.name,
          visit.shg.district.name,
          visit.shg.block.name,
          visit.village.name,
          visit.shg.name,
          visit.shg_member.name,
          visit.spouse_father_name_shown,
          visit.shg_member.loan_no,
          visit.shg_member.work_activity_name,
          visit.shg_member.mobile,
          visit.shg.office_location,
          visit.shg.borrower_short_address,
          helpers.product_code_label(visit.product),
          visit.purpose,
          visit.observations,
          visit.approval_label,
          visit.created_by&.name,
          visit.dc_approved_by&.name,
          visit.assistant_approved_by&.name,
          visit.approval_remarks
        ])
      end
    end
  end

  def set_visit_record
    @visit_record = visible_visit_records.find(params[:id])
  end

  def duplicate_visit_for(visit_record)
    VisitRecord.duplicate_of(visit_record).first
  end

  def attach_duplicate_photo(existing_visit, new_visit)
    return unless new_visit.photo.attached?

    existing_visit.photo.attach(new_visit.photo.blob)
  end

  def deduplicate_visits_by_member(visits)
    latest_visit_ids = visits
      .distinct(false)
      .reselect("DISTINCT ON (visit_records.shg_member_id) visit_records.id")
      .reorder("visit_records.shg_member_id, visit_records.visit_number DESC, visit_records.visit_date DESC, visit_records.updated_at DESC, visit_records.id DESC")

    visits.where(id: latest_visit_ids)
  end

  def visit_record_params
    params.require(:visit_record).permit(:block_id, :village_id, :shg_id, :shg_member_id, :product_id, :spouse_father_name, :visit_date, :purpose, :observations, :photo, :active)
  end

  def visit_records_return_params
    preserved_index_params(VISIT_INDEX_PARAMS)
  end

  def visit_records_return_path
    with_results_anchor(visit_records_path(visit_records_return_params))
  end
end
