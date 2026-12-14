import Foundation

/// Responses recorded from the two search services, cut down to the fields Friday reads. The
/// Wikipedia text is from Wikipedia (CC BY-SA 4.0); the abstract is DuckDuckGo's copy of it.
/// `instantNothing` is what the Instant Answer API returns for a question it has no answer to.
enum WebSamples {
    static let wikipediaOunce = #"""
{
 "batchcomplete": true,
 "query": {
  "pages": [
   {
    "pageid": 146839,
    "ns": 0,
    "title": "Gram",
    "index": 3,
    "extract": "The gram (originally gramme; SI unit symbol g) is a unit of mass in the International System of Units (SI) equal to one thousandth of a kilogram.\nOriginally defined in 1795 as \"the absolute weight of a volume of pure water equal to the cube of the hundredth part of a metre [1 cm3], and at the temperature of melting ice\", the defining temperature (0 °C) was later changed to the temperature of maximum density of water (approximately 4 °C). Subsequent redefinitions agree with this original definition to within 30 parts per million (0.003%), with the maximum density of water remaining very close to 1 g/cm3, as shown by modern measurements.\nBy the late 19th century, there was an effort to make the base unit the kilogram and the gram a derived unit. In 1960, the new International System of Units defined a gram as one thousandth of a kilogram (i.e., one gram is 1×10−3 kg).",
    "fullurl": "https://en.wikipedia.org/wiki/Gram"
   },
   {
    "pageid": 169942,
    "ns": 0,
    "title": "Troy weight",
    "index": 1,
    "extract": "Troy weight is a system of units of mass whose origin is uncertain. By far the most common troy unit is the troy ounce (oz t), the standard mass unit for precious metals in industry and in trade; it equals 31.1034768 grams. The troy weight units are the grain, the pennyweight (24 grains), the troy ounce (20 pennyweights), and the troy pound (12 troy ounces). The troy grain is equal to the grain unit of the avoirdupois and apothecaries' systems, but the troy ounce is heavier than the avoirdupois ounce, and the troy pound is lighter than the avoirdupois pound.",
    "fullurl": "https://en.wikipedia.org/wiki/Troy_weight"
   },
   {
    "pageid": 180279,
    "ns": 0,
    "title": "Ounce",
    "index": 2,
    "extract": "The  ounce () is any of several different units of mass, weight, or volume and is derived almost unchanged from the uncia, an Ancient Roman unit of measurement.\nThe avoirdupois ounce (exactly 28.349523125 g) is 1⁄16 avoirdupois pound; this is the United States customary and British imperial ounce. It is primarily used in the United States.\nAlthough the avoirdupois ounce is the mass measure used for most purposes, the 'troy ounce' of exactly 31.1034768 g is used instead for the mass of precious metals such as gold, silver, platinum, palladium, rhodium, etc.\nThe term 'ounce' is also used in other contexts:\n\nThe ounce-force is a measure of force (see below).",
    "fullurl": "https://en.wikipedia.org/wiki/Ounce"
   }
  ]
 }
}
"""#

    static let wikipediaPeru = #"""
{
 "batchcomplete": true,
 "query": {
  "pages": [
   {
    "pageid": 85423,
    "ns": 0,
    "title": "Lima",
    "index": 2,
    "extract": "Lima is the capital and largest city of Peru, as well as a primate city. It is located in the valleys of the Chillón, Rímac and Lurín Rivers, in the desert zone of the central coastal part of the country, overlooking the Pacific Ocean. The city is considered the political, cultural, financial and commercial center of Peru. Jurisdictionally, the metropolis extends mainly within the province of Lima and in a smaller portion, to the west, within the Constitutional Province of Callao, where the seaport and the Jorge Chávez Airport are located. Both provinces have had regional autonomy since 2002.",
    "fullurl": "https://en.wikipedia.org/wiki/Lima"
   },
   {
    "pageid": 170691,
    "ns": 0,
    "title": "Peru",
    "index": 3,
    "extract": "Peru, officially the Republic of Peru, is a country in western South America. It is bordered to the north by Ecuador and Colombia, to the east by Brazil, to the southeast by Bolivia, to the south by Chile, and to the south and west by the Pacific Ocean. Peru is a megadiverse country, with habitats ranging from the arid plains of the Pacific coastal region in the west, to the peaks of the Andes mountains extending from the north to the southeast of the country, to the tropical Amazon basin rainforest in the east with the Amazon River. Peru has a population of over 32 million, and its capital and largest city is Lima. At 1,285,216 km2 (496,225 sq mi), Peru is the 19th largest country in the world, and the third largest in South America.",
    "fullurl": "https://en.wikipedia.org/wiki/Peru"
   },
   {
    "pageid": 29935597,
    "ns": 0,
    "title": "Capital punishment in Peru",
    "index": 1,
    "extract": "Capital punishment in Peru was last used in 1979. In the same year, the death penalty was abolished for ordinary crimes. Peru is one of seven countries that has abolished capital punishment for \"ordinary crimes only.\" Peru voted in favor of the United Nations moratorium on the death penalty in 2007, 2008, 2010, 2012, 2014, 2016, 2018, and 2020. Peru is not a signatory to the Second Optional Protocol to the International Covenant on Civil and Political Rights.",
    "fullurl": "https://en.wikipedia.org/wiki/Capital_punishment_in_Peru"
   }
  ]
 }
}
"""#

    static let wikipediaNothing = #"""
{
 "batchcomplete": true
}
"""#

    static let instantLima = #"""
{
 "Abstract": "Lima is the capital and largest city of Peru, as well as a primate city. It is located in the valleys of the Chillón, Rímac and Lurín Rivers, in the desert zone of the central coastal part of the country, overlooking the Pacific Ocean. The city is considered the political, cultural, financial and commercial center of Peru. Jurisdictionally, the metropolis extends mainly within the province of Lima and in a smaller portion, to the west, within the Constitutional Province of Callao, where the seaport and the Jorge Chávez Airport are located. Both provinces have had regional autonomy since 2002. The 2023 census projection indicates that the city of Lima has an estimated population of 10,092,000 inhabitants, making it the second-most populous city in South America after São Paulo and the largest Spanish-speaking city in the world in terms of city proper population.",
 "AbstractSource": "Wikipedia",
 "AbstractText": "Lima is the capital and largest city of Peru, as well as a primate city. It is located in the valleys of the Chillón, Rímac and Lurín Rivers, in the desert zone of the central coastal part of the country, overlooking the Pacific Ocean. The city is considered the political, cultural, financial and commercial center of Peru. Jurisdictionally, the metropolis extends mainly within the province of Lima and in a smaller portion, to the west, within the Constitutional Province of Callao, where the seaport and the Jorge Chávez Airport are located. Both provinces have had regional autonomy since 2002. The 2023 census projection indicates that the city of Lima has an estimated population of 10,092,000 inhabitants, making it the second-most populous city in South America after São Paulo and the largest Spanish-speaking city in the world in terms of city proper population.",
 "AbstractURL": "https://en.wikipedia.org/wiki/Lima",
 "Answer": "",
 "AnswerType": "",
 "Definition": "",
 "DefinitionSource": "",
 "DefinitionURL": "",
 "Heading": "Lima",
 "Type": "A",
 "Redirect": "",
 "RelatedTopics": [],
 "Results": []
}
"""#

    static let instantNothing = #"""
{
 "Abstract": "",
 "AbstractSource": "",
 "AbstractText": "",
 "AbstractURL": "",
 "Answer": "",
 "AnswerType": "",
 "Definition": "",
 "DefinitionSource": "",
 "DefinitionURL": "",
 "Heading": "",
 "Type": "",
 "Redirect": "",
 "RelatedTopics": [],
 "Results": []
}
"""#

}
