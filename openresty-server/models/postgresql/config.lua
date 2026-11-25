-- Database connection configuration
-- Now uses environment variables for security
return {
	host = os.getenv("DB_HOST") or "localhost",
	port = os.getenv("DB_PORT") or "5432",
	user = os.getenv("DB_USER") or "postgres",
	password = os.getenv("DB_PASSWORD") or error("DB_PASSWORD environment variable must be set")
}