import Foundation

/// Modello della memoria (curva dell'oblio a potenza semplificata, stile FSRS).
/// La stabilità S (in giorni) è il tempo dopo cui la probabilità di ricordare scende al 90%.
/// Ogni ripasso riuscito fa crescere S, tanto più quanto più il ricordo si era indebolito
/// (effetto della ripetizione dilazionata): così gli intervalli tra i ripassi si allungano.
enum Memory {
    static func retrievability(stability s: Double, elapsedDays t: Double) -> Double {
        guard s > 0 else { return 0 }
        return pow(0.9, max(0, t) / s)
    }

    /// Giorni dopo l'ultimo ripasso in cui la ritenzione scende alla soglia `target`.
    static func interval(stability s: Double, target: Double) -> Double {
        s * log(target) / log(0.9)
    }

    /// Stabilità iniziale dopo il primo studio, in base a quanto l'argomento è risultato chiaro.
    static func initialTopicStability(confidence: Int) -> Double {
        switch confidence {
        case 1: return 1.0
        case 2: return 1.6
        case 4: return 3.5
        case 5: return 5.0
        default: return 2.5
        }
    }

    /// grade: 1 = non ricordavo, 2 = a fatica, 3 = bene, 4 = facile
    static func reviewed(stability s: Double, elapsedDays t: Double, grade: Int) -> Double {
        let r = retrievability(stability: s, elapsedDays: t)
        let gap = 1 - r
        switch grade {
        case 1: return max(0.8, s * 0.45)
        case 2: return s * (1.2 + 0.6 * gap) + 0.5
        case 4: return s * (2.6 + 2.5 * gap) + 1.5
        default: return s * (1.8 + 2.0 * gap) + 1.0
        }
    }

    /// Quanto è solida la padronanza oltre al semplice ricordo: cresce con i ripassi fatti
    /// (0 ripassi = 85%, 3 o più = 100%).
    static func consolidation(reviews: Int) -> Double {
        0.85 + 0.15 * min(1, Double(reviews) / 3)
    }

    static func initialCardStability(grade: Int) -> Double {
        switch grade {
        case 1: return 0.4
        case 2: return 1.2
        case 4: return 6
        default: return 3
        }
    }

    static func cardRetrievability(_ c: CardState, at date: Date) -> Double {
        retrievability(stability: c.stability, elapsedDays: date.timeIntervalSince(c.last) / 86_400)
    }
}
