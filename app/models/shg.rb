class Shg < ApplicationRecord
  include ApprovalNotifications

  belongs_to :state
  belongs_to :district
  belongs_to :block
  belongs_to :village
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :approved_by, class_name: "User", optional: true
  belongs_to :dc_approved_by, class_name: "User", optional: true
  belongs_to :assistant_approved_by, class_name: "User", optional: true
  has_many :shg_members, dependent: :destroy
  has_many :shg_loans, dependent: :restrict_with_error
  has_many :visit_records, dependent: :restrict_with_error
  has_one_attached :meeting_register
  has_one_attached :meeting_photo

  APPROVAL_STATUSES = [ "draft", "pending_dc", "pending_assistant", "approved", "rejected" ].freeze

  before_validation :build_shg_code, if: -> { shg_code.blank? && name.present? }
  before_validation :set_default_approval_status
  before_validation :sync_location_from_village
  after_update :sync_visit_village_references, if: :saved_change_to_village_id?
  after_update_commit :refresh_loan_emi_schedules, if: :saved_change_to_linkage_date?
  # A draft that became ready later (e.g. meeting files uploaded after the loans
  # were added) goes for approval when it is saved.
  after_update_commit :submit_draft_if_ready, if: :draft?

  validates :state, :district, :block, :village, :name, :shg_code, :linkage_date, presence: true
  validates :name, uniqueness: { case_sensitive: false }
  validates :shg_code, uniqueness: true
  validates :approval_status, inclusion: { in: APPROVAL_STATUSES }
  validate :meeting_files_present
  validate :linkage_date_within_allowed_range, if: :will_save_change_to_linkage_date?
  validate :meeting_register_file_type
  validate :meeting_photo_file_type
  validate :meeting_register_file_size
  validate :meeting_photo_file_size

  def display_name = "#{name} / #{id} / #{village&.name}".squeeze(" ").strip
  def borrower_address = borrower_short_address.presence || office_location.presence || village&.name
  def draft? = approval_status == "draft"
  def pending_approval? = pending_dc? || pending_assistant?
  def pending_dc? = approval_status == "pending_dc"
  def pending_assistant? = approval_status == "pending_assistant"
  def approved? = approval_status == "approved"
  def approval_label = approval_status.to_s.titleize
  def approval_month_date = linkage_date
  # Once a DC has approved (pending Assistant Admin or approved), CRPs can no
  # longer correct the SHG, its members or loans. CRP_EDIT_AFTER_DC_APPROVAL=1
  # turns the temporary edit access back on.
  def locked_for_crp?
    return false if ENV["CRP_EDIT_AFTER_DC_APPROVAL"] == "1"

    pending_assistant? || approved?
  end

  # A DC approves a month's data only after that month has closed
  # (the record's month is before the current month).
  def dc_approval_month_closed?(as_of = Date.current)
    approval_month_date.blank? || approval_month_date < as_of.beginning_of_month
  end

  def dc_approval_opens_on
    approval_month_date&.next_month&.beginning_of_month
  end

  # Why a draft has not gone for approval yet, shown under its status.
  def draft_reason
    return unless draft?
    return "Add at least one active member loan to send for approval" unless ready_for_approval?
    return "Fix before approval: #{errors.full_messages.to_sentence}" unless valid?

    "Ready - save the SHG to send for approval"
  end

  # Disabling SHGs also disables their members, loans and visits.
  def self.disable_with_related!(shg_ids)
    timestamp = Time.current
    transaction do
      where(id: shg_ids, active: true).update_all(active: false, updated_at: timestamp)
      ShgMember.disable_with_related!(ShgMember.where(shg_id: shg_ids).select(:id))
      ShgLoan.where(shg_id: shg_ids, active: true).update_all(active: false, updated_at: timestamp)
      VisitRecord.where(shg_id: shg_ids, active: true).update_all(active: false, updated_at: timestamp)
    end
  end

  def ready_for_approval?
    active_shg_members.exists? && active_member_loans.exists?
  end

  def loans_missing_product
    active_member_loans.where(product_id: nil)
  end

  def product_ready_for_approval?
    loans_missing_product.none?
  end

  def approval_submission_actor
    active_member_loans.includes(:created_by).order(:created_at, :id).last&.created_by || created_by
  end

  def submit_for_approval_if_ready!(user = nil)
    submit_for_approval!(user || approval_submission_actor)
  rescue ActiveRecord::RecordInvalid
    false
  end

  def submit_for_approval!(user = nil)
    return false unless draft?
    return false unless ready_for_approval?

    actor = user || approval_submission_actor
    self.approval_actor = actor
    timestamp = Time.current

    if actor&.assistant_admin?
      update!(
        approval_status: "approved",
        assistant_approved_by: actor,
        assistant_approved_at: timestamp,
        approved_by: actor,
        approved_at: timestamp
      )
    elsif actor&.district_coordinator?
      transaction do
        update!(
          approval_status: "pending_assistant",
          dc_approved_by: actor,
          dc_approved_at: timestamp
        )
        assign_member_loan_numbers!
      end
    else
      update!(
        approval_status: "pending_dc",
        dc_approved_by: nil,
        dc_approved_at: nil,
        assistant_approved_by: nil,
        assistant_approved_at: nil,
        approved_by: nil,
        approved_at: nil
      )
    end
  end

  def approve!(user)
    raise ActiveRecord::RecordInvalid, self unless approvable_by?(user)
    self.approval_actor = user
    if user.district_coordinator? && !ready_for_approval?
      errors.add(:base, "At least one active SHG member loan is required before DC approval")
      raise ActiveRecord::RecordInvalid, self
    end

    if user.district_coordinator? && !product_ready_for_approval?
      errors.add(:base, "Product Type must be selected for every active SHG loan before DC approval")
      raise ActiveRecord::RecordInvalid, self
    end

    if user.district_coordinator?
      transaction do
        update!(
          approval_status: "pending_assistant",
          dc_approved_by: user,
          dc_approved_at: Time.current
        )
        assign_member_loan_numbers!
      end
    else
      update!(
        approval_status: "approved",
        assistant_approved_by: user,
        assistant_approved_at: Time.current,
        approved_by: user,
        approved_at: Time.current
      )
    end
  end

  def reject!(user, remarks = nil)
    raise ActiveRecord::RecordInvalid, self unless rejectable_by?(user)
    self.approval_actor = user

    update!(approval_status: "rejected", approved_by: user, approved_at: Time.current, approval_remarks: remarks)
  end

  def return_for_correction!(user, remarks = nil)
    raise ActiveRecord::RecordInvalid, self unless returnable_by?(user)
    self.approval_actor = user
    self.approval_returned = true

    update!(
      approval_status: "pending_dc",
      dc_approved_by: nil,
      dc_approved_at: nil,
      assistant_approved_by: nil,
      assistant_approved_at: nil,
      approved_by: nil,
      approved_at: nil,
      approval_remarks: remarks.presence || "Returned for correction"
    )
  end

  def approvable_by?(user)
    return false unless user

    (pending_dc? && user.district_coordinator?) ||
      (pending_assistant? && user.assistant_admin?)
  end

  def rejectable_by?(user)
    approvable_by?(user)
  end

  def returnable_by?(user)
    approvable_by?(user)
  end

  def assign_member_loan_numbers!
    ShgMember.assign_missing_loan_numbers_for_active_loans(active_member_loans.select(:shg_member_id))
  end

  private

  def active_shg_members
    shg_members.where(active: true)
  end

  def active_member_loans
    shg_loans.joins(:shg_member).where(active: true, shg_members: { active: true })
  end

  def set_default_approval_status
    self.approval_status ||= "draft"
  end

  def sync_location_from_village
    return unless village

    self.block = village.block
    self.district = village.block&.district
    self.state = village.block&.district&.state
  end

  def sync_visit_village_references
    visit_records.where.not(village_id: village_id).update_all(village_id: village_id, updated_at: Time.current)
  end

  def submit_draft_if_ready
    submit_for_approval_if_ready!
  end

  # Loans take their disbursement date from the linkage date, and their
  # collection dates follow it too.
  def refresh_loan_emi_schedules
    shg_loans.where.not(distribution_date: linkage_date).update_all(distribution_date: linkage_date, updated_at: Time.current)
    shg_loans.find_each(&:ensure_emi_schedule!)
  end

  # No future linkage dates. New SHGs start from 1 Aug 2026; existing SHGs can
  # still have an older date corrected.
  def linkage_date_within_allowed_range
    return if linkage_date.blank?

    errors.add(:linkage_date, "cannot be in the future") if linkage_date > Date.current
    if new_record? && linkage_date < ShgLoan::MIN_DISBURSEMENT_DATE
      errors.add(:linkage_date, "cannot be before #{ShgLoan::MIN_DISBURSEMENT_DATE.strftime('%d/%m/%Y')}")
    end
  end

  def build_shg_code
    prefix = [ state&.code, district&.code, block&.code, village&.code ]
      .compact_blank
      .join("-")
      .upcase
    clean_name = name.to_s.parameterize(separator: "").upcase.first(8)
    base = [ prefix, clean_name ].compact_blank.join("-")
    self.shg_code = base
    return unless Shg.exists?(shg_code: shg_code)

    self.shg_code = "#{base}-#{Time.current.strftime('%H%M%S')}"
  end

  def meeting_files_present
    errors.add(:meeting_register, "must be uploaded") unless meeting_register.attached?
    errors.add(:meeting_photo, "must be uploaded") unless meeting_photo.attached?
  end

  def meeting_register_file_type
    return unless meeting_register.attached?

    allowed_types = %w[application/pdf image/jpeg image/png image/webp]
    return if allowed_types.include?(meeting_register.blob.content_type)

    errors.add(:meeting_register, "must be PDF, JPG, PNG or WEBP")
  end

  def meeting_photo_file_type
    return unless meeting_photo.attached?

    allowed_types = %w[application/pdf image/jpeg image/png image/webp]
    return if allowed_types.include?(meeting_photo.blob.content_type)

    errors.add(:meeting_photo, "must be PDF, JPG, PNG or WEBP")
  end

  def meeting_register_file_size
    validate_attachment_size(meeting_register, :meeting_register)
  end

  def meeting_photo_file_size
    validate_attachment_size(meeting_photo, :meeting_photo)
  end

  def validate_attachment_size(attachment, field)
    return unless attachment.attached?
    return if attachment.blob.byte_size <= 5.megabytes

    errors.add(field, "must be 5 MB or smaller")
  end
end
