const int SECOND = 30;  // sim frames per second at speed 1.0
const int MINUTE = 60 * SECOND;

const int ASSIGN_TIMEOUT = 5 * MINUTE;

const int SQUARE_SIZE = 8;

const AIFloat3 RgtVector(1.0f, 0.0f, 0.0f);

// 1 = normal. Repetitive level-1 traces are printed only at 2 (GenericHelpers::VERBOSE_PREFIXES);
// the DLL's own lines have a matching gate ("log_level" in the config JSON, util/LogLevel.h).
const uint LOG_LEVEL = 1;
