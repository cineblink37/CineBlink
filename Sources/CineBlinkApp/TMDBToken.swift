import SwiftUI

/// The read-access token of the app for TMDB (themoviedb.org), so that nobody needs an account of their own.
enum TMDBToken {
    static let effective = "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJiNTA3MDAyODE2NDVjMjFiMjdiYTI0Zjk0NDVkYTU5OCIsIm5iZiI6MTc5NzA4NTkyMi4yODcwMDAyLCJzdWIiOiI2YjFkNWFlMjAzYjViNTg1Mzk0NDdlNGYiLCJzY29wZXMiOlsiYXBpX3JlYWQiXSwidmVyc2lvbiI6MX0.jzQBEXaWLWz3wD82LiKcFO4X9v6aCJqZFPerKpFuoB8"
}

/// The attribution TMDB asks for, shown next to the online lookup.
struct TMDBNotice: View {
    var body: some View {
        Text("“Look up online” asks TMDB (director, DOP, editor, composer); only title and year are sent. This product uses the TMDB API but is not endorsed or certified by TMDB.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
