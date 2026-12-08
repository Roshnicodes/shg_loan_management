namespace :disable_sync do
  # Records still active although their SHG or member is disabled
  # (disabled before disabling cascaded to related records).
  def disable_sync_counts
    disabled_shgs = Shg.where(active: false).select(:id)
    disabled_members = ShgMember.where(active: false).select(:id)
    {
      "Members of disabled SHGs" => ShgMember.where(active: true, shg_id: disabled_shgs).count,
      "Loans of disabled SHGs" => ShgLoan.where(active: true, shg_id: disabled_shgs).count,
      "Visits of disabled SHGs" => VisitRecord.where(active: true, shg_id: disabled_shgs).count,
      "Loans of disabled members" => ShgLoan.where(active: true, shg_member_id: disabled_members).count,
      "Visits of disabled members" => VisitRecord.where(active: true, shg_member_id: disabled_members).count
    }
  end

  desc "Preview records still active under a disabled SHG or member (no data changed)"
  task preview: :environment do
    disable_sync_counts.each { |label, count| puts "#{label}: #{count}" }
    puts "No data changed. Run disable_sync:apply CONFIRM=YES to disable them."
  end

  desc "Disable members, loans and visits of disabled SHGs, and loans and visits of disabled members. Requires CONFIRM=YES"
  task apply: :environment do
    abort "Refusing to change records. First run disable_sync:preview, then rerun with CONFIRM=YES." unless ENV["CONFIRM"] == "YES"

    before = disable_sync_counts
    disabled_shg_ids = Shg.where(active: false).pluck(:id)
    Shg.disable_with_related!(disabled_shg_ids)
    ShgMember.disable_with_related!(ShgMember.where(active: false).select(:id))
    before.each { |label, count| puts "#{label}: #{count} disabled" }
  end
end
