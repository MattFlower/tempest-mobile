/// The companion API the app speaks to `tempest-companion` (PLAN.md section 3).
///
/// The app never compares daemon versions to decide what it can do. It reads the
/// feature list from `GET /v1/hello` instead. This is only the path prefix it uses.
public enum CompanionAPI {
    public static let version = "v1"
}
